# frozen_string_literal: true

require 'mkit/settings'
require 'mkit/config/config'

module MKIt
  # How a pod leaves: it first stops being sent traffic and keeps serving what it already had (`drain_seconds`), then
  # it is told to stop and has `termination_grace_seconds` to exit before it is killed.
  #
  # mkit.pod in mkit_config.yml has the values for every service; a service may set its own in its definition (the
  # same two keys, at the root of `service:`). A key the service does not set takes the configured value.
  module Termination
    KEYS = %w[drain_seconds termination_grace_seconds].freeze
    DEFAULTS = { 'drain_seconds' => 5, 'termination_grace_seconds' => 5 }.freeze

    Policy = Struct.new(:drain_seconds, :termination_grace_seconds)

    def self.settings(section = Config.section('pod'))
      settings = Settings.new(DEFAULTS, section)
      KEYS.each { |key| settings.require_integer([key], 0) }
      settings
    end

    # service: anything that answers drain_seconds and termination_grace_seconds (nil when it does not set them)
    def self.policy(service, settings = self.settings)
      Policy.new(*KEYS.map { |key| service.public_send(key) || settings.dig(key) })
    end

    # config: the hash of a service definition (the `service:` of the yaml)
    def self.validate(config)
      KEYS.each do |key|
        value = config[key]
        next if value.nil? || (value.is_a?(Integer) && value >= 0)

        raise InvalidConfigurationException,
              "MKIt :: Invalid Configuration :: #{key} must be an integer >= 0, not #{value.inspect}"
      end
      true
    end
  end
end
