require 'shellwords'
require 'mkit/container/registry'
require 'mkit/container/utf8_buffer'
require 'mkit/container/docker/stream_demux'

module MKIt
  # Runs a command in a pod through the container runtime and bridges its stream to a websocket.
  #
  # With a tty (the default) the stream is one: it goes as it comes, in text messages. Without one (tty=false: the
  # client has no terminal) stdout and stderr come apart: stdout in text messages, stderr in binary ones. The client
  # says it has no more input with a binary message.
  #
  # The websocket is closed with the code 4000 + the exit code of the command (4000..4255), when the runtime says it:
  # the websocket has no other place to tell how the command ended.
  class ContainerExecCommand
    EXIT_CODE_BASE = 4000

    def initialize(pod, ws, options: {}, containers: Container::Registry.api.containers)
      @containers = containers
      @pod = pod
      @ws = ws
      @detached = options[:detached] == 'true'
      @tty = options[:tty] != 'false'
      @cmd = command_from(Array(options[:varargs]))
    end

    def register
      @socket = @containers.attach_exec(@pod.name, @cmd, detached: @detached, tty: @tty)
      @stdout_thread = Thread.new { pump_output }
      listen_to_input unless @detached
      @stdout_thread
    end

    def unregister
      @stdout_thread&.kill
      @socket&.close unless @socket&.closed?
    end

    def close(code = nil)
      @ws.close_websocket(code) unless @ws.nil?
    end

    private

    # The arguments of the client are the command, as they are (a quoted argument is one). Only a single string is
    # split as a shell would (`mkit exec web -- "ls -l"`).
    def command_from(args)
      args = args.map(&:to_s)
      args.size == 1 ? Shellwords.split(args.first) : args
    end

    def listen_to_input
      @ws.onmessage { |msg| write(msg) }
      @ws.onbinary { |_| @socket.close_write rescue nil } unless @tty
    end

    def write(data)
      @socket.write(data)
    rescue StandardError
      nil # the command is gone: its output says so
    end

    def pump_output
      @tty ? pump_text : pump_frames
    ensure
      code = exit_code
      @socket.close unless @socket.closed?
      close(code)
    end

    def pump_text
      text = Container::Utf8Buffer.new
      while (data = @socket.readpartial(4096))
        out = text.feed(data)
        @ws.send(out) unless out.empty?
      end
    rescue EOFError, IOError, Errno::ECONNRESET
      # exec finished: send what was held back
      rest = text.flush
      @ws.send(rest) unless rest.empty?
    end

    def pump_frames
      demux = Container::Docker::StreamDemux.new
      while (data = @socket.readpartial(4096))
        demux.feed(data) { |text, stream| relay(text, stream) }
      end
    rescue EOFError, IOError, Errno::ECONNRESET
      demux.flush { |text, stream| relay(text, stream) }
    end

    def relay(text, stream)
      stream == :stderr ? @ws.send_binary(text) : @ws.send(text)
    end

    # the websocket code that tells how the command ended; nil (a normal close) when the runtime does not say
    def exit_code
      code = @socket.respond_to?(:exit_code) ? @socket.exit_code : nil
      EXIT_CODE_BASE + code.clamp(0, 255) if code.is_a?(Integer)
    rescue StandardError
      nil
    end
  end
end
