# # frozen_string_literal: true
require 'faye/websocket'
require 'eventmachine'
require 'json'
require 'io/console'
require 'net/http'
require 'openssl'
require 'mkit/client/console_websocket_client'
require 'mkit/client/log_websocket_client'
require 'mkit/client/connection_failed'
require 'mkit/client/command_exited'
require 'mkit/client/request_failed'

module MKIt
  class WebSocketClient

    # fetch: how the server is asked, without the upgrade, why it refused a connection (uri, headers -> the response)
    def initialize(server_url, my_id, fetch: method(:http_get))
      @server_url = server_url
      @my_id = my_id
      @fetch = fetch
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
      report(client.error, uri)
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
    def report(error, uri)
      return if error.nil?

      failed = MKIt::ConnectionFailed.from_name(@server_url, error)
      raise failed if failed

      status = error[/Unexpected response code: (\d+)/, 1]
      raise refused(uri, status) if status

      p [:error, error]
    end

    # The handshake only says the status. The server says why (the service is not there...) to the same request
    # without the upgrade, and that is what is shown, as the other commands do.
    def refused(ws_uri, status)
      response = @fetch.call(ws_uri.sub(/\Aws/, 'http'), { 'X-API-KEY' => @my_id })
      return RequestFailed.from(response) if response && response.code == status

      RequestFailed.new("the server refused the connection (#{status})")
    rescue StandardError
      RequestFailed.new("the server refused the connection (#{status})")
    end

    def http_get(uri, headers)
      target = URI(uri)
      Net::HTTP.start(target.host, target.port, use_ssl: target.scheme == 'https', verify_mode: OpenSSL::SSL::VERIFY_NONE,
                                                open_timeout: 5, read_timeout: 5) do |http|
        http.request(Net::HTTP::Get.new(target.request_uri, headers))
      end
    end
  end
end



