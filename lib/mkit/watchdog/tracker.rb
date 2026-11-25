# frozen_string_literal: true

module MKIt
  module Watchdog
    # Follows the results of one probe on one pod run and tells when it changes between healthy and unhealthy.
    #  - the first execution is due after initial_delay (plus start_delay, the restart backoff), then every interval
    #  - healthy after success_threshold successes in a row, unhealthy after failure_threshold failures in a row
    class Tracker
      attr_reader :status, :last_message

      def initialize(probe, started_at:, start_delay: 0)
        @probe = probe
        @next_run = started_at + probe.initial_delay + start_delay
        @status = :unknown
        @successes = 0
        @failures = 0
      end

      def due?(now)
        now >= @next_run
      end

      # Records a result; returns the new status (:healthy / :unhealthy) when it changed, nil otherwise.
      def record(result, now)
        @next_run = now + @probe.interval
        result.ok? ? success : failure(result.message)
      end

      private

      def success
        @failures = 0
        @successes += 1
        change_to(:healthy) if @successes >= @probe.success_threshold
      end

      def failure(message)
        @successes = 0
        @failures += 1
        @last_message = message
        change_to(:unhealthy) if @failures >= @probe.failure_threshold
      end

      def change_to(status)
        return nil if @status == status

        @status = status
      end
    end
  end
end
