# frozen_string_literal: true

module MKIt
  module Workflow
    # Periodically flags the workflows that waited too long for an event (Engine#expire) and wakes the ones whose
    # retry is due (Engine#retry_due).
    class Timer
      def initialize(engine:, interval: 5)
        @engine = engine
        @interval = interval
      end

      def start
        @thread ||= Thread.new { loop_expire }
      end

      def stop
        @thread&.kill
        @thread = nil
      end

      private

      def loop_expire
        loop do
          begin
            @engine.expire
            @engine.retry_due
          rescue StandardError => e
            MKItLogger.error("workflow timer failed: #{e.message}")
          end
          sleep(@interval)
        end
      end
    end
  end
end
