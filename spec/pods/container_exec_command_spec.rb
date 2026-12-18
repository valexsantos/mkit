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

    it 'sends the stdout and the stderr apart, each in a JSON message' do
      reader, writer = IO.pipe
      containers.stubs(:attach_exec).returns(reader)
      thread = exec_command(varargs: ['x'], tty: 'false').register
      writer.write(frame(1, "out\n") + frame(2, "err\n") + frame(1, 'more'))
      writer.close
      thread.join(1)

      assert_equal [{ 'stream' => 'stdout', 'data' => "out\n" }, { 'stream' => 'stderr', 'data' => "err\n" },
                    { 'stream' => 'stdout', 'data' => 'more' }], ws.sent.map { |m| JSON.parse(m) }
    end

    it 'writes the stdin of the client to the command' do
      socket = StringIO.new
      containers.stubs(:attach_exec).returns(socket)
      exec_command(varargs: ['cat'], tty: 'false').register
      ws.handler.call({ stdin: 'one ' }.to_json)
      ws.handler.call({ stdin: 'two' }.to_json)

      assert_equal 'one two', socket.string
    end

    it 'closes the input of the command when the client says it has no more' do
      socket = StringIO.new
      containers.stubs(:attach_exec).returns(socket)
      exec_command(varargs: ['cat'], tty: 'false').register
      ws.handler.call({ stdin: 'data' }.to_json)
      refute socket.closed_write?
      ws.handler.call({ eof: true }.to_json)

      assert socket.closed_write?
    end

    it 'does not write to the command what is not input' do
      socket = StringIO.new
      containers.stubs(:attach_exec).returns(socket)
      exec_command(varargs: ['cat'], tty: 'false').register
      ['not json', '{"other":1}', '[1]', '{"stdin":3}'].each { |message| ws.handler.call(message) }

      assert_equal '', socket.string
      refute socket.closed_write?
    end

    it 'writes the messages as they are when there is a tty (a key at a time)' do
      socket = StringIO.new
      containers.stubs(:attach_exec).returns(socket)
      exec_command(varargs: ['sh']).register
      ws.handler.call('{"stdin":"x"}')

      assert_equal '{"stdin":"x"}', socket.string
    end
  end
end
