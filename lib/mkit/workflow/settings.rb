# frozen_string_literal: true

require 'mkit/settings'
require 'mkit/config/config'

module MKIt
  module Workflow
    # mkit.workflow in mkit_config.yml.
    #  - defaults: retries / backoff of the steps that neither the configuration nor their definition set
    #  - steps:    retries / backoff of one step: steps: { <workflow>: { <step>: { retries:, backoff: } } }
    # A step takes the first it finds of: its entry in `steps`, what its definition declares, `defaults`.
    DEFAULTS = {
      'retention_days' => 7,
      'timer_interval' => 5,
      'ready_timeout' => 300,
      'defaults' => { 'retries' => 0, 'backoff' => 5 },
      'steps' => {}
    }.freeze

    def self.settings(section = Config.section('workflow'))
      settings = Settings.new(DEFAULTS, section)
      %w[retention_days timer_interval ready_timeout].each { |name| settings.require_integer([name], 1) }
      settings.require_integer(%w[defaults retries], 0)
      settings.require_integer(%w[defaults backoff], 1)
      validate_steps(settings)
      settings
    end

    def self.validate_steps(settings)
      settings.dig('steps').each do |workflow, steps|
        steps.each do |step, values|
          settings.require_integer(['steps', workflow, step, 'retries'], 0) if values.key?('retries')
          settings.require_integer(['steps', workflow, step, 'backoff'], 1) if values.key?('backoff')
        end
      end
    end
    private_class_method :validate_steps
  end
end
