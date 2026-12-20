# frozen_string_literal: true

require 'mkit/config/config'
require 'mkit/vault/errors'

module MKIt
  module Vault
    # One vault of the `vault` section of mkit_config.yml (read again each time: it may change while the daemon runs).
    #   vault:
    #     mkit:
    #       address: http://127.0.0.1:8200
    #       token_file: /etc/mkit/vault.token   # or token: s.xxx
    #       kv_version: 2                       # 1 or 2 (default 2)
    #       ca_file: /etc/mkit/vault-ca.pem     # optional
    #       insecure: false                     # true: do not verify the certificate (like curl -k; default false)
    #       timeout: 5                          # seconds of each request (default 5)
    class Settings
      DEFAULT_KV_VERSION = 2
      DEFAULT_TIMEOUT = 5

      attr_reader :name, :address, :kv_version, :ca_file, :timeout, :insecure

      def self.for(name, section: Config.fresh_section('vault'))
        config = section.is_a?(Hash) ? section[name] : nil
        unless config.is_a?(Hash)
          raise Error, "vault '#{name}' is not configured (mkit_config.yml has: #{names(section).join(', ').then { |n| n.empty? ? 'none' : n }})"
        end

        new(name, config)
      end

      def self.names(section)
        section.is_a?(Hash) ? section.keys.map(&:to_s) : []
      end

      def initialize(name, config)
        @name = name
        @address = config['address'].to_s
        @kv_version = config.fetch('kv_version', DEFAULT_KV_VERSION)
        @ca_file = config['ca_file']
        @timeout = config.fetch('timeout', DEFAULT_TIMEOUT)
        @insecure = config.fetch('insecure', false)
        @token = config['token']
        @token_file = config['token_file']
        validate
      end

      # the token: the one of the file (read now) or the one written in the configuration
      def token
        return @token.to_s unless @token.to_s.empty?
        raise Error, "vault '#{name}' has no token (token or token_file)" if @token_file.to_s.empty?

        File.read(@token_file).strip
      rescue SystemCallError
        raise Error, "vault '#{name}': cannot read the token file #{@token_file}"
      end

      private

      def validate
        raise Error, "vault '#{name}' has no address" if address.empty?
        raise Error, "vault '#{name}': kv_version must be 1 or 2, not #{kv_version.inspect}" unless [1, 2].include?(kv_version)
        unless [true, false].include?(insecure)
          raise Error, "vault '#{name}': insecure must be true or false, not #{insecure.inspect}"
        end
        return if timeout.is_a?(Numeric) && timeout.positive?

        raise Error, "vault '#{name}': timeout must be a number of seconds above 0, not #{timeout.inspect}"
      end
    end
  end
end
