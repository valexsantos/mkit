# frozen_string_literal: true

module MKIt
  module Watchdog
    # Seconds to wait after the nth failure in a row: none for the first, then base, 2*base, 4*base... up to max.
    class Backoff
      def initialize(base:, max:)
        @base = base
        @max = max
      end

      def self.from(settings)
        new(base: settings.dig('backoff_base'), max: settings.dig('backoff_max'))
      end

      def seconds(failures)
        failures.zero? ? 0 : [@base * (2**(failures - 1)), @max].min
      end
    end
  end
end
