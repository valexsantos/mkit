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
        @last = nil
      end

      # What the last call to #decide found: the state (STATES), the recommendation before it was stabilized (nil without a
      # reading) and the seconds the policy still has to wait to act on what it wants (nil when it is not waiting for
      # time: a window to fill, or the one since the last change).
      Observation = Struct.new(:state, :recommended, :blocked_seconds)

      # why nothing is done now (or what is): see Observation. `busy` is said by whoever asks, when a job is changing the pods
      STATES = %w[scaling_up scaling_down waiting_window steady no_reading busy].freeze

      attr_reader :last

      # current: pods the service has; utilization: the CPU the pods use over what they requested (1.0 is all of it), nil
      # when it is not known; now: seconds; last_scaled_at: seconds of the last change of the number, or nil.
      # The number of pods it should have, or nil to leave them as they are (#last says why).
      def decide(current:, utilization:, now:, last_scaled_at:)
        return note('no_reading') if utilization.nil? || current < 1

        @started_at ||= now
        recommended = recommend(current, utilization)
        remember(now, recommended)
        up = stabilized(now, @autoscale.scale_up_window, :min)
        return act('scaling_up', recommended, up) if up && up > current

        down = stabilized(now, @autoscale.scale_down_window, :max)
        return act('scaling_down', recommended, current - 1) if down && down < current && down_wait(now, last_scaled_at).zero?
        return note('waiting_window', recommended, down_wait(now, last_scaled_at)) if down && down < current

        wait_or_steady(recommended, current, now)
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

      # seconds until a change down is allowed: a whole window after the last change
      def down_wait(now, last_scaled_at)
        return 0 if last_scaled_at.nil?

        [@autoscale.scale_down_window - (now - last_scaled_at), 0].max
      end

      # it wants a number but the windows do not agree yet (or the one of the history is not full), or it is where it wants
      def wait_or_steady(recommended, current, now)
        return note('steady', recommended) if recommended == current

        window = recommended > current ? @autoscale.scale_up_window : @autoscale.scale_down_window
        filling = [window - (now - @started_at), 0].max
        note('waiting_window', recommended, filling.positive? ? filling : nil)
      end

      def act(state, recommended, replicas)
        @last = Observation.new(state, recommended, nil)
        replicas
      end

      def note(state, recommended = nil, blocked_seconds = nil)
        @last = Observation.new(state, recommended, blocked_seconds)
        nil
      end
    end
  end
end
