# frozen_string_literal: true

require 'mkit/settings'
require 'mkit/config/config'

module MKIt
  module Watchdog
    # mkit.watchdog in mkit_config.yml; `probes` are the defaults of the settings a service probe does not give
    DEFAULTS = {
      'tick' => 1,
      'backoff_base' => 5,
      'backoff_max' => 300,
      'stable_after' => 600,
      'probes' => { 'interval' => 10, 'timeout' => 2, 'failure_threshold' => 3, 'success_threshold' => 1,
                    'initial_delay' => 0 }
    }.freeze

    def self.settings(section = Config.section('watchdog'))
      settings = Settings.new(DEFAULTS, section)
      %w[tick backoff_base backoff_max stable_after].each { |name| settings.require_integer([name], 1) }
      settings
    end
  end
end
