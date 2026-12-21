# frozen_string_literal: true

require 'mkit/autoscaler/settings'

module MKIt
  # What the two controllers share for `mkit hpa`: the status of a service (with the CPU the collector sees on the pods
  # the autoscaler counts) and the text the client prints for it.
  module HpaHelper
    LABELS = [['configured', 'autoscale block'], ['enabled', 'autoscaler'], ['current', 'pods'], ['desired', 'desired'],
              ['min', 'min_replicas'], ['max', 'max_replicas'], ['target', 'target (% of requests.cpu)'],
              ['utilization', 'utilization (%)'], ['last_scaled_at', 'last change']].freeze

    # the Hash of Service#hpa_status
    def hpa_status_of(srv)
      ready_since = Time.now - MKIt::Autoscaler.settings.dig('warmup')
      srv.hpa_status(utilization: MKIt::System[:collector].utilization(srv.name, ready_since: ready_since))
    end

    # aligned "label  value" lines; no reading is said as such, a warning has its own line
    def hpa_text(srv, status)
      width = LABELS.map { |_, label| label.size }.max
      lines = LABELS.map { |key, label| "#{label.ljust(width)}  #{hpa_value(status, key)}" }
      lines.unshift("#{srv.name}")
      "#{[*lines, *status['warnings'].map { |w| "warning: #{w}" }].join("\n")}\n"
    end

    private

    def hpa_value(status, key)
      value = status[key]
      case value
      when nil then key == 'utilization' ? 'no reading' : '-'
      when true then 'on'
      when false then 'off'
      else value.to_s
      end
    end
  end
end
