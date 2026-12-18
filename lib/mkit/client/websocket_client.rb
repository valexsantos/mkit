# # frozen_string_literal: true
require 'faye/websocket'
require 'eventmachine'
require 'json'
require 'io/console'
require 'mkit/client/console_websocket_client'
require 'mkit/client/log_websocket_client'
require 'mkit/client/connection_failed'
require 'mkit/client/command_exited'

module MKIt
  class WebSocketClient

    def initialize(server_url, my_id)
      @server_url = server_url
      @my_id = my_id
      uri = URI(@server_url)
      use_ssl = uri.scheme == 'https'
      @options = use_ssl ? { tls: { :verify_peer => false } } : {}
      @options[:headers] = { 'X-API-KEY' => @my_id }
      url_prefix = use_ssl ? "wss" : "ws"
      @ws_url = "#{url_prefix}://#{uri.host}:#{uri.port}"
    end

    def request(request, request_data)
      uri = request[:uri]
      unless request[:params].nil? || request[:params].empty?
        uri = uri + '?' + request[:params].map { |k| "#{k}=#{query_value(request_data[k])}" }.join('&')
      end
      uri = ERB.new("#{@ws_url}#{uri}").result_with_hash(request_data)

      case request[:verb].to_sym
      when :ws_console
        client = ConsoleWebSocketClient.new(uri, @options)
      when :ws
        client = LogWebSocketClient.new(uri, @options)
      end
      result = client.doIt
      report(client.error)
      exited(request[:verb], result)
    end

    private

    # The template of a flag in commands.yaml (`<%=true%>`) is left for the ERB of the address. What the user typed is
    # encoded: a space, a >, a ; or a ç are not an address.
    def query_value(value)
      value.to_s.split(/(<%.*?%>)/).map { |part| part.start_with?('<%') ? part : URI.encode_www_form_component(part) }.join
    end

    # what `mkit exec` returns is how the command ended (not a text to print): a code that is not 0 is the one mkit ends with
    def exited(verb, result)
      return result unless verb.to_sym == :ws_console
      raise CommandExited.new(result) if result.to_i.positive?

      nil
    end

    # a connection that could not be made is said as in the other commands; any other error is shown as it always was
    def report(error)
      return if error.nil?

      failed = MKIt::ConnectionFailed.from_name(@server_url, error)
      raise failed if failed

      p [:error, error]
    end
  end
end



