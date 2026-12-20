# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'
require 'mkit/vault/errors'

module MKIt
  module Vault
    # A vault of the KV secrets engine (Vault or OpenBao, versions 1 and 2) over its HTTP API. What it says when
    # something goes wrong names the vault and the place of the secret, never the token nor a value.
    class Client
      def initialize(settings)
        @settings = settings
      end

      # the keys and the values of the secret: { 'KEY' => 'value' }
      def read(reference)
        body = get(reference, 'read')
        keys = @settings.kv_version == 2 ? body.dig('data', 'data') : body['data']
        return keys if keys.is_a?(Hash)

        raise Error, "#{prefix}: #{reference.location} has an answer mkit does not understand"
      end

      # the value of the key of the reference
      def value(reference)
        keys = read(reference)
        return keys[reference.key].to_s if keys.key?(reference.key)

        raise Error, "#{prefix}: #{reference.location} has no key '#{reference.key}'"
      end

      private

      def prefix
        "vault '#{@settings.name}'"
      end

      def get(reference, action)
        request(Net::HTTP::Get, data_path(reference), reference, action)
      end

      # KV v2 has /data/ between the mount and the path
      def data_path(reference)
        @settings.kv_version == 2 ? "/v1/#{reference.mount}/data/#{reference.path}" : "/v1/#{reference.mount}/#{reference.path}"
      end

      def request(verb, path, reference, action, body: nil)
        uri = URI.join(@settings.address, path)
        req = verb.new(uri)
        req['X-Vault-Token'] = @settings.token
        req.body = JSON.generate(body) if body
        answer(http(uri).request(req), reference, action)
      rescue SystemCallError, SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError => e
        raise Error, "#{prefix} is not reachable at #{@settings.address}: #{e.message}"
      end

      def http(uri)
        http = Net::HTTP.new(uri.host, uri.port)
        http.open_timeout = http.read_timeout = @settings.timeout
        http.use_ssl = uri.scheme == 'https'
        http.ca_file = @settings.ca_file if http.use_ssl? && @settings.ca_file
        http
      end

      def answer(response, reference, action)
        case response.code.to_i
        when 200..299 then response.body.to_s.empty? ? {} : JSON.parse(response.body)
        when 404 then raise Error, "#{prefix}: there is no secret at #{reference.location} (404)"
        when 403 then raise Error, "#{prefix}: the token cannot #{action} #{reference.location} (403)"
        else raise Error, "#{prefix}: #{reference.location} answered #{response.code}#{said(response)}"
        end
      rescue JSON::ParserError
        raise Error, "#{prefix}: #{reference.location} has an answer mkit does not understand"
      end

      # what the vault said went wrong (its `errors`), when it says
      def said(response)
        errors = JSON.parse(response.body.to_s)['errors']
        errors.is_a?(Array) && !errors.empty? ? ": #{errors.join(', ')}" : ''
      rescue JSON::ParserError
        ''
      end
    end
  end
end
