# frozen_string_literal: true

require 'mkit/settings'
require 'mkit/config/config'

module MKIt
  # What decides how many pods a service has from the CPU they use (see lib/mkit/autoscaler.rb). mkit.hpa in
  # mkit_config.yml:
  #  - interval:  seconds between the decisions
  #  - tolerance: % around the target inside which nothing changes (10: a target of 70 acts above 77)
  #  - warmup:    seconds a pod is ready before its CPU counts
  class Autoscaler
    DEFAULTS = { 'interval' => 15, 'tolerance' => 10, 'warmup' => 60 }.freeze

    def self.settings(section = Config.section('hpa'))
      settings = Settings.new(DEFAULTS, section)
      settings.require_integer(['interval'], 1)
      settings.require_integer(['warmup'], 0)
      validate_tolerance(settings)
      settings
    end

    def self.validate_tolerance(settings)
      value = settings.require_integer(['tolerance'], 0)
      return if value <= 100

      raise InvalidConfigurationException, "MKIt :: Invalid Configuration :: tolerance must be at most 100, not #{value}"
    end
    private_class_method :validate_tolerance
  end
end
