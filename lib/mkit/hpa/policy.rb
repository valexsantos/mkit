# frozen_string_literal: true

module MKIt
  module HPA
    # How many pods a service should have from the CPU its pods use. No I/O: what is measured and the time come in, a
    # number or nil (no change) comes out, so the rules are tested with a table.
    #
    # Every call is one recommendation: ceil(current x use / target), held to the bounds, or the current number when the
    # use is inside the tolerance. What is done is not the last recommendation but a stabilized one, so a peak or a dip
    # does not make the number jump:
    #  - up: the smallest recommendation of the last scale_up window, when it is above the current number
    #  - down: the biggest recommendation of the last scale_down window, when it is below, one pod at a time and no
    #    sooner than one window after the last change
    # Nothing is done before a whole window of what it saw (a daemon that just started has no history: it would take a
    # dip of the first minute for a quiet service).
    class Policy
      # autoscale: MKIt::HPA::Autoscale; min, max: the bounds; tolerance: % around the target where nothing changes
      def initialize(autoscale:, min:, max:, tolerance:)
        @autoscale = autoscale
        @min = min
        @max = max
        @tolerance = tolerance
        reset
      end

      # Forgets what it saw: the windows start again (the autoscaler was off, or the service changed).
      def reset
        @history = []
        @started_at = nil
      end

      # current: pods the service has; utilization: the CPU the pods use over what they requested (1.0 is all of it), nil
      # when it is not known; now: seconds; last_scaled_at: seconds of the last change of the number, or nil.
      # The number of pods it should have, or nil to leave them as they are.
      def decide(current:, utilization:, now:, last_scaled_at:)
        return nil if utilization.nil? || current < 1

        @started_at ||= now
        remember(now, recommend(current, utilization))
        up = stabilized(now, @autoscale.scale_up_window, :min)
        return up if up && up > current

        down = stabilized(now, @autoscale.scale_down_window, :max)
        return nil unless down && down < current && allowed_down?(now, last_scaled_at)

        current - 1
      end

      private

      def recommend(current, utilization)
        ratio = (utilization * 100.0 / @autoscale.target).round(6)
        wanted = (ratio - 1.0).abs.round(6) <= @tolerance / 100.0 ? current : (current * ratio).round(6).ceil
        wanted.clamp(@min, @max)
      end

      def remember(now, recommendation)
        @history << [now, recommendation]
        oldest = now - [@autoscale.scale_up_window, @autoscale.scale_down_window].max
        @history.shift while @history.first[0] < oldest
      end

      # the smallest (:min) or the biggest (:max) recommendation of the last `window` seconds, once a whole window was seen
      def stabilized(now, window, pick)
        return nil if now - @started_at < window

        @history.select { |at, _| at >= now - window }.map(&:last).public_send(pick)
      end

      def allowed_down?(now, last_scaled_at)
        last_scaled_at.nil? || now - last_scaled_at >= @autoscale.scale_down_window
      end
    end
  end
end
