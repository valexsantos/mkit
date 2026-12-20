# frozen_string_literal: true

require 'mkit/vault/errors'

module MKIt
  module Vault
    # vault://<name>/<mount>/<path>#<key>: a secret of a vault. <name> is a vault of mkit_config.yml, <mount> the engine
    # of the vault where the secret lives (`vault kv get <mount>/<path>`), <key> one value of the secret. The whole
    # value of a variable, not a part of a text.
    class Reference
      SCHEME = 'vault://'

      attr_reader :name, :mount, :path, :key

      def self.reference?(value)
        value.is_a?(String) && value.start_with?(SCHEME)
      end

      # require_key: false for what works on a whole secret (list, remove)
      # folder: true for what lists: the mount alone (vault://mkit/secret) or a path that ends with / is a folder
      def self.parse(text, require_key: true, folder: false)
        body, key = text.to_s.delete_prefix(SCHEME).split('#', 2)
        name, mount, *path = body.to_s.split('/', -1)
        path = path.join('/')
        path = path.chomp('/') if folder
        new(text, name, mount, path, key, require_key, folder)
      end

      def initialize(text, name, mount, path, key, require_key, folder = false)
        @text = text
        @name = name
        @mount = mount
        @path = path
        @key = key
        @folder = folder
        validate(require_key)
      end

      # the place of the secret in the vault, as the command line of a vault says it
      def location
        path.empty? ? "#{mount}/" : "#{mount}/#{path}"
      end

      def to_s
        @text
      end

      private

      def validate(require_key)
        complete = [name, mount].none? { |part| part.to_s.empty? } && (@folder || !path.empty?) && !path.start_with?('/') && !path.end_with?('/') &&
                   !path.include?('//')
        raise Error, "'#{@text}' is not a vault reference: use vault://<vault>/<mount>/<path>#<key>" unless complete
        raise Error, "'#{@text}' has no key: use vault://<vault>/<mount>/<path>#<key>" if require_key && key.to_s.empty?
      end
    end
  end
end
