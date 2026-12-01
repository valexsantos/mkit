# frozen_string_literal: true

require 'mkit/settings'
require 'mkit/config/config'

module MKIt
  # mkit.jobs in mkit_config.yml: how the job manager looks at the queue.
  #  - interval: seconds between looks when nothing wakes it (a published job does, so it only covers what does not)
  #  - threads:  jobs that run at the same time: of different services, those of one service always run in turn
  module Jobs
    DEFAULTS = { 'interval' => 10, 'threads' => 4 }.freeze

    def self.settings(section = Config.section('jobs'))
      settings = Settings.new(DEFAULTS, section)
      DEFAULTS.each_key { |key| settings.require_integer([key], 1) }
      settings
    end
  end
end
