# frozen_string_literal: true
require 'faye/websocket'
require 'eventmachine'
require 'json'
require 'io/console'

module MKIt
  # `mkit exec`. With a terminal it is a console: the keys go raw to the command, and what it writes comes back as it
  # is (one stream). Without one (a script, a pipe) it does not need a terminal: stdin is sent until its end, stdout
  # and stderr of the command come apart, and nothing is printed that the command did not write. In both the client exits with the exit code of the command. Without a terminal every message is a JSON
  # object (see ContainerExecCommand): {"stream":"stdout"|"stderr","data":"..."} from the server, {"stdin":"..."} and
  # {"eof":true} from here.
  class ConsoleWebSocketClient
    # the server closes the websocket with 4000 + the exit code of the command
    EXIT_CODE_BASE = 4000

    # the message of the error that ended the connection, nil when it ended without one
    attr_reader :error
    # how the command ended, nil when the server did not say it
    attr_reader :exit_code
    attr_reader :uri

    def self.exit_code_from(close_code)
      code = close_code.to_i - EXIT_CODE_BASE
      code if close_code && (0..255).cover?(code)
    end

    def initialize(uri, options, stdin: $stdin, stdout: $stdout, stderr: $stderr)
      @stdin = stdin
      @stdout = stdout
      @stderr = stderr
      @uri = tty? ? uri : "#{uri}#{uri.include?('?') ? '&' : '?'}tty=false"
      @options = options
    end

    def tty?
      @stdin.tty?
    end

    # returns the exit code of the command (nil when it is not known)
    def doIt
      EM.run do
        ws = Faye::WebSocket::Client.new(@uri, nil, @options)
        send_later = ->(data) { EM.next_tick { ws&.send(data) } }

        ws.on(:open) { |_event| greet }
        ws.on(:message) { |event| show(event.data) }
        ws.on(:error) do |event|
          @error = event.message
          ws = nil
          EventMachine.stop
        end
        ws.on(:close) do |event|
          ws = nil
          @exit_code = self.class.exit_code_from(event.code)
          @stdout.puts "\r\n" if tty?
          EventMachine.stop
        end

        Thread.new { read_input(send_later) }
      end
      @exit_code
    end

    # what the server sends: with a terminal it is the output as it comes; without one, a JSON message with the stream
    def show(message)
      return write(@stdout, message) if tty?

      output = JSON.parse(message)
      write(output['stream'] == 'stderr' ? @stderr : @stdout, output['data'].to_s)
    rescue JSON::ParserError
      nil # not what this client asked for
    end

    # stdin is sent until its end, and then the server is told there is no more
    def pump_input(send)
      loop { send.call({ stdin: @stdin.readpartial(4096).scrub }.to_json) }
    rescue EOFError
      send.call({ eof: true }.to_json)
    end

    private

    def write(io, text)
      io.print(text)
      io.flush
    end

    def greet
      return unless tty?

      @stdout.puts 'Connected to remote server'
      @stdout.puts "\r\n"
    end

    def read_input(send)
      tty? ? pump_keys(send) : pump_input(send)
    rescue StandardError => e
      # a thread that fails alone leaves the command hanging with nobody to say why
      @error ||= e.message
      EM.next_tick { EventMachine.stop }
    end

    # the keys of the terminal go one by one, as they are typed; the end of the input ends the connection
    def pump_keys(send)
      @stdin.raw do
        while (key = @stdin.getc)
          send.call(key)
        end
      end
      EM.next_tick { EventMachine.stop }
    end
  end
end
