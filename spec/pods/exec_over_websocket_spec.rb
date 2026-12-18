# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'sinatra/base'
require 'thin'
require 'faye/websocket'
require 'eventmachine'
require 'json'
require 'socket'
require 'mkit/pods/container_exec_command'
require 'mkit/app/helpers/web_socket_helper'

# ContainerExecCommand on the websocket library the server really uses (faye-websocket, on thin, through WebSocketPeer)
# and a real websocket client: a fake websocket cannot tell what the library does not have
describe 'exec over a websocket' do
  # a command that has run: what it wrote (frames of the multiplexed stream), and how it ended
  class FakeExec
    attr_reader :received, :exit_code

    # reads_input: the command goes on until its input ends (as cat does)
    def initialize(frames, exit_code, reads_input: false)
      @reads_input = reads_input
      @frames = frames
      @exit_code = exit_code
      @reader, @writer = IO.pipe
      @received = +''
      @eof = false
    end

    def start
      Thread.new do
        @frames.each { |frame| @writer.write(frame) }
        @writer.close unless @reads_input
      end
    end

    def readpartial(size) = @reader.readpartial(size)
    def write(data) = @received << data
    def close_write
      @eof = true
      @writer.close unless @writer.closed?
    end

    def eof? = @eof
    def close = @reader.close
    def closed? = @reader.closed?
  end

  def frame(type, payload)
    [type, 0, 0, 0, payload.bytesize].pack('CCCCN') + payload
  end

  def free_port
    server = TCPServer.new('127.0.0.1', 0)
    server.addr[1].tap { server.close }
  end

  # the server of a route: a Sinatra app that serves the websocket as the controllers do
  def app_for(exec)
    containers = Object.new
    containers.define_singleton_method(:attach_exec) { |*_args, **_opts| exec.tap(&:start) }
    Class.new(Sinatra::Base) do
      set :sockets, []
      set :listeners, []
      helpers MKIt::WebSocketHelper
      get '/exec' do
        serve_websocket do |ws|
          MKIt::ContainerExecCommand.new(Struct.new(:name).new('p1'), ws,
                                         options: { varargs: ['x'], tty: params['tty'] }, containers: containers)
        end
      end
    end
  end

  # runs the exchange: returns what the client saw; `then_send` is what it sends once open
  def exchange(exec, query, then_send: [])
    port = free_port
    seen = { text: [], binary: [], code: nil, error: nil }
    Timeout.timeout(10) do
      EM.run do
        Thin::Logging.silent = true
        Thin::Server.start('127.0.0.1', port, app_for(exec), signals: false)
        EM.add_timer(0.2) do
          ws = Faye::WebSocket::Client.new("ws://127.0.0.1:#{port}/exec?#{query}")
          ws.on(:open) { then_send.each { |message| ws.send(message) } }
          ws.on(:message) { |e| (e.data.is_a?(Array) ? seen[:binary] : seen[:text]) << e.data }
          ws.on(:error) { |e| seen[:error] = e.message }
          ws.on(:close) { |e| seen[:code] = e.code; EM.stop }
        end
      end
    end
    seen
  end

  it 'sends the output and then closes with 4000 + the exit code, with a tty' do
    seen = exchange(FakeExec.new([frame(1, 'hello')], 3), 'tty=true')

    assert_nil seen[:error]
    assert_equal 4003, seen[:code]
  end

  it 'without a tty sends the stdout as text and the stderr as binary, and the exit code' do
    seen = exchange(FakeExec.new([frame(1, "out\n"), frame(2, "err\n")], 2), 'tty=false')

    assert_nil seen[:error]
    assert_equal ["out\n"], seen[:text]
    assert_equal ["err\n"], seen[:binary].map { |bytes| bytes.pack('C*') }
    assert_equal 4002, seen[:code]
  end

  it 'without a tty takes the input and the end of it (an empty binary message)' do
    exec = FakeExec.new([], 0, reads_input: true)
    exchange(exec, 'tty=false', then_send: ['abc', []])

    assert_equal 'abc', exec.received
    assert_predicate exec, :eof?
  end
end
