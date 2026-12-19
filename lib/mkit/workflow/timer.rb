# frozen_string_literal: true

require 'mkit/ticker'

module MKIt
  module Workflow
    # Periodically flags the workflows that waited too long for an event (Engine#expire) and wakes the ones whose
    # retry is due (Engine#retry_due) or whose pause is over (Engine#wake_due).
    class Timer
      # ready: while the daemon is not ready (the runtime is away) it does nothing: a workflow that waited for something
      # that could not happen is not one that timed out, and compensating it would undo pods that are there.
      def initialize(engine:, interval: 5, ready: -> { true })
        @engine = engine
        @interval = interval
        @ready = ready
      end

      def ticker
        @ticker ||= Ticker.new(name: 'workflow timer', interval: @interval) do
          next unless @ready.call

          @engine.expire
          @engine.retry_due
          @engine.wake_due
        end
      end

      def start
        ticker.start
      end

      def stop
        ticker.stop
      end
    end
  end
end
