# frozen_string_literal: true

require 'mkit/exceptions'

module MKIt
  # A section of the server configuration (mkit_config.yml) read with the defaults of the code behind it: a
  # key the file does not have answers its default, so the file only needs the keys that differ.
  class Settings
    def initialize(defaults, overrides = nil)
      @values = merge(defaults, overrides.is_a?(Hash) ? overrides : {})
    end

    def dig(*keys)
      @values.dig(*keys.map(&:to_s))
    end

    def to_h
      @values
    end

    # the value at the path must be an integer of at least `minimum`
    def require_integer(path, minimum)
      value = dig(*path)
      return value if value.is_a?(Integer) && value >= minimum

      raise InvalidConfigurationException,
            "MKIt :: Invalid Configuration :: #{path.join('.')} must be an integer >= #{minimum}, not #{value.inspect}"
    end

    private

    def merge(defaults, overrides)
      defaults.merge(overrides) do |_key, default, override|
        default.is_a?(Hash) && override.is_a?(Hash) ? merge(default, override) : override
      end
    end
  end
end
