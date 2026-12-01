# frozen_string_literal: true

require 'mkit/config/config'
require 'mkit/exceptions'

module MKIt
  # The variables every pod gets, from mkit.pod.environment in mkit_config.yml. They are read when a container is
  # created (the file may change while the daemon runs) and the environment of the service wins over them.
  #
  # `${service.name}`, `${service.version}` and `${pod.name}` in a value are replaced by what they name; any other
  # name is an error. Only these values are expanded, never the environment of a service.
  module PodEnvironment
    NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/.freeze
    TOKEN = /\$\{([^}]*)\}/.freeze
    PATH = 'mkit.pod.environment'

    # => { 'NAME' => 'value' } (every value a string)
    def self.for(service:, pod_name:, section: Config.fresh_section('pod'))
      variables = section['environment']
      return {} if variables.nil?

      raise invalid(PATH, 'must be a map of NAME: value') unless variables.is_a?(Hash)

      names = { 'service.name' => -> { service.name }, 'service.version' => -> { service.version },
                'pod.name' => -> { pod_name } }
      variables.to_h { |key, value| [name(key), expand(key, value, names)] }
    end

    def self.name(key)
      return key.to_s if key.to_s.match?(NAME)

      raise invalid("#{PATH}.#{key}", 'is not a valid variable name')
    end

    def self.expand(key, value, names)
      unless [String, Numeric, TrueClass, FalseClass].any? { |type| value.is_a?(type) }
        raise invalid("#{PATH}.#{key}", "must be text, a number or true/false, not #{value.inspect}")
      end

      value.to_s.gsub(TOKEN) do
        names.fetch(Regexp.last_match(1)) { raise invalid("#{PATH}.#{key}", "unknown ${#{Regexp.last_match(1)}}") }.call
      end
    end

    def self.invalid(path, reason)
      InvalidConfigurationException.new("MKIt :: Invalid Configuration :: #{path} #{reason}")
    end
    private_class_method :name, :expand, :invalid
  end
end
