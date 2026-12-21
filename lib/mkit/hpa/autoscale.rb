# frozen_string_literal: true

require 'mkit/exceptions'

module MKIt
  module HPA
    # What a service says about how it is autoscaled (the `autoscale` block of its definition):
    #  - target:            % of the CPU each pod requested the average use should stay at
    #  - scale_up_window:   seconds the autoscaler waits (taking the smallest of what it recommended) before adding pods
    #  - scale_down_window: the same before removing them (taking the biggest)
    # The bounds are the service's min_replicas and max_replicas.
    Autoscale = Struct.new(:target, :scale_up_window, :scale_down_window) do
      DEFAULTS = { 'target' => 70, 'scale_up_window' => 30, 'scale_down_window' => 300 }.freeze
      KEYS = %w[target scale_up scale_down].freeze
      WINDOW_KEYS = %w[window].freeze

      # The block of the definition (nil: none) as an Autoscale, or nil without it. A block needs the CPU request: the
      # target is a share of it. Raises InvalidConfigurationException for anything it does not accept.
      def self.parse(section, requests_cpu:)
        return nil if section.nil?

        raise_bad_configuration 'autoscale must be a map (target, scale_up, scale_down)' unless section.is_a?(Hash)
        raise_bad_configuration 'autoscale needs resources.requests.cpu: the target is a share of it' if requests_cpu.nil?

        reject_unknown('autoscale', section, KEYS)
        new(target_of(section), window_of(section, 'scale_up', 'scale_up_window'),
            window_of(section, 'scale_down', 'scale_down_window'))
      end

      def self.target_of(section)
        return DEFAULTS['target'] unless section.key?('target')

        value = section['target']
        raise_bad_configuration 'autoscale target must be a whole number, 1 or more' unless value.is_a?(Integer) && value >= 1

        value
      end

      def self.window_of(section, name, default)
        return DEFAULTS[default] unless section.key?(name)

        block = section[name]
        raise_bad_configuration "autoscale #{name} must be a map (window)" unless block.is_a?(Hash)

        reject_unknown("autoscale #{name}", block, WINDOW_KEYS)
        return DEFAULTS[default] unless block.key?('window')

        value = block['window']
        raise_bad_configuration "autoscale #{name} window must be a whole number, 0 or more" unless value.is_a?(Integer) && value >= 0

        value
      end

      def self.reject_unknown(where, map, known)
        unknown = map.keys.map(&:to_s) - known
        raise_bad_configuration "#{where} has an unknown key '#{unknown.first}' (#{known.join(', ')})" if unknown.any?
      end
      private_class_method :target_of, :window_of, :reject_unknown
    end
  end
end
