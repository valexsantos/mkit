# frozen_string_literal: true

require 'mkit/settings'
require 'mkit/config/config'

module MKIt
  # What reads the CPU and memory of the pods into memory (see lib/mkit/collector.rb). mkit.collector in
  # mkit_config.yml:
  #  - interval:    seconds between the readings of the pods
  #  - window:      seconds of readings kept for each container
  #  - rate_window: seconds the CPU rate is worked out over (it needs two readings in it)
  #  - throttling:  where the CPU throttling comes from: `calculated` (the CPU against its limit, no more is read) or
  #                 `cgroup` (the cgroup of the container, which the daemon must be able to read: same host, cgroup v2)
  class Collector
    THROTTLING = %w[calculated cgroup].freeze
    DEFAULTS = { 'interval' => 15, 'window' => 120, 'rate_window' => 60, 'throttling' => 'calculated' }.freeze

    def self.settings(section = Config.section('collector'))
      settings = Settings.new(DEFAULTS, section)
      %w[interval window rate_window].each { |key| settings.require_integer([key], 1) }
      validate_windows(settings)
      validate_throttling(settings)
      settings
    end

    def self.validate_windows(settings)
      interval, window, rate = %w[interval window rate_window].map { |key| settings.dig(key) }
      # the readings are a little more than an interval apart (the loop waits after each one), so a window of one
      # interval would never have two
      fail_with('rate_window', "must be at least two intervals (#{interval * 2}) to have two readings in it") if rate < interval * 2
      fail_with('window', "must be at least two intervals (#{interval * 2})") if window < interval * 2
      fail_with('rate_window', "must not be longer than the window (#{window}) the readings are kept for") if rate > window
    end

    def self.validate_throttling(settings)
      return if THROTTLING.include?(settings.dig('throttling'))

      fail_with('throttling', "must be one of #{THROTTLING.join(', ')}, not #{settings.dig('throttling').inspect}")
    end

    def self.fail_with(key, message)
      raise InvalidConfigurationException, "MKIt :: Invalid Configuration :: collector.#{key} #{message}"
    end
    private_class_method :validate_windows, :validate_throttling, :fail_with
  end
end
