# frozen_string_literal: true

require 'spec_helper'
require 'mkit/pods/container_exec_command'

describe MKIt::ContainerExecCommand do
  let(:containers) { mock('containers') }
  let(:ws) { FakeWs.new }
  let(:pod) { stub(name: 'p1') }

  def exec_command(options)
    described_class.new(pod, ws, options: options, containers: containers)
  end

  it 'bridges the exec stream to the websocket' do
    reader, writer = IO.pipe
    containers.expects(:attach_exec).with('p1', %w[ls -l], detached: false, tty: true).returns(writer)
    cmd = exec_command(varargs: ['ls -l'])
    thread = cmd.register
    assert_respond_to ws.handler, :call
    writer.close
    thread.join(1)
    assert ws.closed?
    reader.close
  end

  describe 'the command' do
    def command_of(varargs)
      seen = nil
      containers.stubs(:attach_exec).with { |_pod, cmd, **_| seen = cmd }.returns(StringIO.new)
      exec_command(varargs: varargs).register
      seen
    end

    it 'is the arguments the client sent, as they are: a quoted argument stays one' do
      assert_equal ['sh', '-c', 'echo a; echo b >&2'], command_of(['sh', '-c', 'echo a; echo b >&2'])
      assert_equal ['sh', '-c', 'wc -l'], command_of(['sh', '-c', 'wc -l'])
    end

    it 'is split like a shell does when it is one string (mkit exec web -- "ls -l")' do
      assert_equal %w[ls -l], command_of(['ls -l'])
      assert_equal ['echo', 'a b'], command_of(['echo "a b"'])
    end
  end

  it 'keeps the characters split between reads whole' do
    reader, writer = IO.pipe
    containers.stubs(:attach_exec).returns(reader)
    thread = exec_command(varargs: ['cat']).register
    bytes = 'ção'.b
    writer.write(bytes[0, 2])
    writer.flush
    sleep 0.05
    writer.write(bytes[2..])
    writer.close
    thread.join(1)
    assert_equal 'ção', ws.sent.join
    assert(ws.sent.all?(&:valid_encoding?))
  end

  it 'relays websocket messages to the exec stdin' do
    socket = StringIO.new
    containers.stubs(:attach_exec).returns(socket)
    exec_command(varargs: ['sh']).register
    ws.handler.call('ls')
    assert_equal 'ls', socket.string
  end

  it 'does not relay input when detached' do
    containers.expects(:attach_exec).with('p1', %w[sleep 1], detached: true, tty: true).returns(StringIO.new)
    exec_command(varargs: ['sleep 1'], detached: 'true').register
    assert_nil ws.handler
  end

  it 'closes the stream on unregister' do
    socket = StringIO.new
    containers.stubs(:attach_exec).returns(socket)
    cmd = exec_command(varargs: ['sh'])
    cmd.register
    cmd.unregister
    assert socket.closed?
  end

  describe 'the command ends' do
    def session(io, exit_code)
      Struct.new(:io, :exit_code) do
        def readpartial(n) = io.readpartial(n)
        def write(data) = io.write(data)
        def close = io.close
        def closed? = io.closed?
      end.new(io, exit_code)
    end

    it 'closes the websocket with the exit code (4000 + the code), for the client to exit with it' do
      reader, writer = IO.pipe
      containers.stubs(:attach_exec).returns(session(reader, 3))
      thread = exec_command(varargs: ['false']).register
      writer.close
      thread.join(1)

      assert_equal 4003, ws.close_code
    end

    it 'closes it as usual when the runtime does not say the code' do
      reader, writer = IO.pipe
      containers.stubs(:attach_exec).returns(session(reader, nil))
      thread = exec_command(varargs: ['x']).register
      writer.close
      thread.join(1)

      assert_nil ws.close_code
      assert ws.closed?
    end
  end

  describe 'without a tty' do
    def frame(type, payload)
      [type, 0, 0, 0, payload.bytesize].pack('CCCCN') + payload
    end

    it 'asks the runtime for no tty' do
      containers.expects(:attach_exec).with('p1', %w[ls], detached: false, tty: false).returns(StringIO.new)
      exec_command(varargs: ['ls'], tty: 'false').register
    end

    it 'sends the stdout as text and the stderr as binary, apart' do
      reader, writer = IO.pipe
      containers.stubs(:attach_exec).returns(reader)
      thread = exec_command(varargs: ['x'], tty: 'false').register
      writer.write(frame(1, "out\n") + frame(2, "err\n") + frame(1, 'more'))
      writer.close
      thread.join(1)

      assert_equal ["out\n", 'more'], ws.sent
      assert_equal ["err\n"], ws.sent_binary
    end

    it 'writes the stdin of the client to the command' do
      socket = StringIO.new
      containers.stubs(:attach_exec).returns(socket)
      exec_command(varargs: ['cat'], tty: 'false').register
      ws.handler.call('one ')
      ws.handler.call('two')

      assert_equal 'one two', socket.string
    end

    it 'closes the input of the command when the client says it has no more (a binary message)' do
      socket = StringIO.new
      containers.stubs(:attach_exec).returns(socket)
      exec_command(varargs: ['cat'], tty: 'false').register
      ws.handler.call('data')
      refute socket.closed_write?
      ws.binary_handler.call('')

      assert socket.closed_write?
    end

    it 'does not wait for the end of the input when there is a tty' do
      containers.stubs(:attach_exec).returns(StringIO.new)
      exec_command(varargs: ['sh']).register

      assert_nil ws.binary_handler
    end
  end
end
