# frozen_string_literal: true

require 'mkit/config/config'
require 'mkit/exceptions'
require 'mkit/vault/client'
require 'mkit/vault/reference'
require 'mkit/vault/settings'

module MKIt
  module Vault
    # The variables of a service that are a reference to a vault. The value is read when a container is created and
    # lives only in the memory of that call: the definition of the service keeps the reference.
    module Resolver
      module_function

      # { 'NAME' => value-or-reference } => the same with the references replaced by what the vault says.
      # Raises Vault::Error (the message names the variable, never the value).
      def resolve(env, client_for: ->(name) { Client.new(Settings.for(name)) })
        read = {}
        env.to_h do |name, value|
          next [name, value] unless Reference.reference?(value)

          [name, (read[value] ||= fetch(name, value, client_for))]
        end
      end

      # A reference that is malformed, or to a vault that is not configured, is the fault of the definition: a 400 when
      # the service is created or updated. Nothing is read from the vault (it may be away, and the secret may change).
      def validate(env, section: Config.fresh_section('vault'))
        (env || {}).each do |name, value|
          next unless Reference.reference?(value)

          Settings.for(Reference.parse(value).name, section: section)
        rescue Error => e
          raise InvalidConfigurationException, "environment #{name}: #{e.message}"
        end
      end

      def fetch(name, value, client_for)
        reference = Reference.parse(value)
        client_for.call(reference.name).value(reference)
      rescue Error => e
        raise Error, "#{e.message} (variable #{name})"
      end
    end
  end
end
