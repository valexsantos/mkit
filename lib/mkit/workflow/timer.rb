# frozen_string_literal: true

require 'mkit/ticker'

module MKIt
  module Workflow
    # Periodically flags the workflows that waited too long for an event (Engine#expire) and wakes the ones whose
    # retry is due (Engine#retry_due) or whose pause is over (Engine#wake_due).
    class Timer
      def initialize(engine:, interval: 5)
        @engine = engine
        @interval = interval
      end

      def ticker
        @ticker ||= Ticker.new(name: 'workflow timer', interval: @interval) do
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
