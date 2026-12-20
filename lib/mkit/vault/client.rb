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

      # Puts one key in the secret, keeping the others (the vault replaces the whole secret): it reads, merges, writes.
      def write(reference, value)
        keys = existing(reference).merge(reference.key => value)
        store(reference, keys)
      end

      # Removes one key; the secret goes (all its versions) when it was the last one.
      def delete_key(reference)
        keys = read(reference)
        raise Error, "#{prefix}: #{reference.location} has no key '#{reference.key}'" unless keys.key?(reference.key)

        keys.delete(reference.key)
        keys.empty? ? delete_secret(reference) : store(reference, keys)
      end

      def delete_secret(reference)
        path = @settings.kv_version == 2 ? "/v1/#{reference.mount}/metadata/#{reference.path}" : data_path(reference)
        request(Net::HTTP::Delete, path, reference, 'delete')
        nil
      end

      # what is under a path: the secrets, and the paths that go on (they end with /). [] when there is nothing.
      def list(reference)
        request(Net::HTTP::Get, "#{list_path(reference)}?list=true", reference, 'list').dig('data', 'keys') || []
      rescue NotFound
        []
      end

      # the names of the keys of a secret (never the values)
      def keys(reference)
        read(reference).keys.sort
      end

      # Is the token valid (and what can it do on a secret, when a reference is given)? Says what the vault says.
      def test(reference = nil)
        response = raw(Net::HTTP::Get, '/v1/auth/token/lookup-self')
        unless response.code.to_i == 200
          raise Error, "#{prefix}: the token is not valid or cannot look itself up (#{response.code})"
        end

        result = { 'address' => @settings.address, 'policies' => JSON.parse(response.body).dig('data', 'policies') }
        result['capabilities'] = capabilities(reference) if reference
        result
      rescue SystemCallError, SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError => e
        raise Error, "#{prefix} is not reachable at #{@settings.address}: #{e.message}"
      end

      private

      def capabilities(reference)
        path = data_path(reference).delete_prefix('/v1/')
        body = JSON.parse(raw(Net::HTTP::Post, '/v1/sys/capabilities-self', { 'paths' => [path] }).body)
        body['capabilities'] || body.dig('data', 'capabilities') || []
      end

      # the keys of the secret, or none when it does not exist yet
      def existing(reference)
        read(reference)
      rescue NotFound
        {}
      end

      def store(reference, keys)
        body = @settings.kv_version == 2 ? { 'data' => keys } : keys
        request(Net::HTTP::Post, data_path(reference), reference, 'write', body: body)
        nil
      end

      def prefix
        "vault '#{@settings.name}'"
      end

      def get(reference, action)
        request(Net::HTTP::Get, data_path(reference), reference, action)
      end

      # KV v2 has /data/ between the mount and the path
      # the folder, with the / the vault wants after a mount (and nothing more when the path is empty)
      def list_path(reference)
        base = @settings.kv_version == 2 ? "/v1/#{reference.mount}/metadata/" : "/v1/#{reference.mount}/"
        "#{base}#{reference.path}"
      end

      def data_path(reference)
        @settings.kv_version == 2 ? "/v1/#{reference.mount}/data/#{reference.path}" : "/v1/#{reference.mount}/#{reference.path}"
      end

      def request(verb, path, reference, action, body: nil)
        answer(raw(verb, path, body), reference, action)
      rescue SystemCallError, SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError => e
        raise Error, "#{prefix} is not reachable at #{@settings.address}: #{e.message}"
      end

      def raw(verb, path, body = nil)
        uri = URI.join(@settings.address, path)
        req = verb.new(uri)
        req['X-Vault-Token'] = @settings.token
        req.body = JSON.generate(body) if body
        http(uri).request(req)
      end

      def http(uri)
        http = Net::HTTP.new(uri.host, uri.port)
        http.open_timeout = http.read_timeout = @settings.timeout
        http.use_ssl = uri.scheme == 'https'
        http.ca_file = @settings.ca_file if http.use_ssl? && @settings.ca_file
        http.verify_mode = OpenSSL::SSL::VERIFY_NONE if http.use_ssl? && @settings.insecure
        http
      end

      def answer(response, reference, action)
        case response.code.to_i
        when 200..299 then response.body.to_s.empty? ? {} : JSON.parse(response.body)
        when 404 then raise NotFound.new("#{prefix}: there is no secret at #{reference.location} (404)", status: 404)
        when 403 then raise Error.new("#{prefix}: the token cannot #{action} #{reference.location} (403)", status: 403)
        else raise Error.new("#{prefix}: #{reference.location} answered #{response.code}#{said(response)}", status: response.code.to_i)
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
