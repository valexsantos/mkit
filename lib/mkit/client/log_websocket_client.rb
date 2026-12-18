# # frozen_string_literal: true
require 'faye/websocket'
require 'eventmachine'
require 'json'
require 'io/console'

module MKIt
  class LogWebSocketClient

    # the message of the error that ended the connection, nil when it ended without one
    attr_reader :error

    def initialize(uri, options, stdout: $stdout)
      @uri = uri
      @options = options
      @stdout = stdout
      trap("SIGINT") do
        puts "Bye..."
        EventMachine.stop
      end
    end

    # a line at a time, as it comes: in a pipe (`| grep`, a file) the output would wait for a buffer to fill
    def show(line)
      @stdout.puts(line)
      @stdout.flush
    end

    def doIt
      EM.run {
        ws = Faye::WebSocket::Client.new(@uri, nil, @options)

        ws.on :open do |_event|
          puts "Connected to remote server"
          puts "\r\n"
        end

        ws.on :message do |event|
          show(event.data)
        end

        ws.on :error do |event|
          @error = event.message
          ws = nil
          EventMachine.stop
        end

        ws.on :close do |_event|
          ws = nil
          puts "\r\n"
          EventMachine.stop
        end
      }
    end
  end
end
