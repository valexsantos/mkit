# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'sinatra/base'
require 'sinatra-websocket'
require 'thin'
require 'faye/websocket'
require 'eventmachine'
require 'json'
require 'socket'
require 'mkit/pods/container_exec_command'

# ContainerExecCommand on the websocket library the server really uses (em-websocket, through sinatra-websocket) and a
# real websocket client: that library has text messages only, which a fake websocket cannot tell
describe 'exec over a websocket' do
  # a command that has run: what it wrote (frames of the multiplexed stream), and how it ended
  class FakeExec
    attr_reader :received

    def initialize(frames, exit_code)
      @frames = frames
      @exit_code = exit_code
      @reader, @writer = IO.pipe
      @received = +''
      @eof = false
    end

    def start
      Thread.new do
        @frames.each { |frame| @writer.write(frame) }
        @writer.close
      end
    end

    def readpartial(size) = @reader.readpartial(size)
    def write(data) = @received << data
    def close_write = @eof = true
    def eof? = @eof
    def close = @reader.close
    def closed? = @reader.closed?
    attr_reader :exit_code
  end

  def frame(type, payload)
    [type, 0, 0, 0, payload.bytesize].pack('CCCCN') + payload
  end

  def free_port
    server = TCPServer.new('127.0.0.1', 0)
    server.addr[1].tap { server.close }
  end

  # runs the exchange: returns what the client saw
  def exchange(exec, query, send_on_open: nil)
    containers = Object.new
    containers.define_singleton_method(:attach_exec) { |*_args, **_opts| exec.tap(&:start) }
    app = Class.new(Sinatra::Base) do
      set :server, 'thin'
      get '/exec' do
        request.websocket do |ws|
          listener = nil
          ws.onopen do
            listener = MKIt::ContainerExecCommand.new(Struct.new(:name).new('p1'), ws,
                                                      options: { varargs: ['x'], tty: params['tty'] },
                                                      containers: containers)
            listener.register
          end
          ws.onclose { listener&.unregister }
        end
      end
    end
    port = free_port
    seen = { messages: [], code: nil, error: nil }
    Timeout.timeout(10) do
      EM.run do
        Thin::Logging.silent = true
        Thin::Server.start('127.0.0.1', port, app, signals: false)
        EM.add_timer(0.2) do
          ws = Faye::WebSocket::Client.new("ws://127.0.0.1:#{port}/exec?#{query}")
          ws.on(:open) { Array(send_on_open).each { |m| ws.send(m) } }
          ws.on(:message) { |e| seen[:messages] << e.data }
          ws.on(:error) { |e| seen[:error] = e.message }
          ws.on(:close) { |e| seen[:code] = e.code; EM.stop }
        end
      end
    end
    seen
  end

  it 'sends the output and then closes with 4000 + the exit code, with a tty' do
    seen = exchange(FakeExec.new([frame(1, 'hello')], 3).tap { |e| e.define_singleton_method(:readpartial) { |_| raise EOFError } },
                    'tty=true')

    assert_nil seen[:error]
    assert_equal 4003, seen[:code]
  end

  it 'without a tty sends the stdout and the stderr apart, as JSON text, and the exit code' do
    exec = FakeExec.new([frame(1, "out\n"), frame(2, "err\n")], 2)
    seen = exchange(exec, 'tty=false')

    assert_nil seen[:error]
    assert_equal [{ 'stream' => 'stdout', 'data' => "out\n" }, { 'stream' => 'stderr', 'data' => "err\n" }],
                 seen[:messages].map { |m| JSON.parse(m) }
    assert_equal 4002, seen[:code]
  end

  it 'without a tty takes the input and the end of it' do
    exec = FakeExec.new([], 0)
    exchange(exec, 'tty=false', send_on_open: [{ stdin: 'abc' }.to_json, { eof: true }.to_json])

    assert_equal 'abc', exec.received
    assert_predicate exec, :eof?
  end
end
