# frozen_string_literal: true

module MKIt
  module Workflow
    # What a step returns to park its workflow until an event arrives, or until the timeout (then it is compensated).
    # A pause (Wait.pause) is a wait that only ends with time: the workflow goes on with the next step.
    Wait = Struct.new(:event, :key, :timeout) do
      def self.pause(seconds)
        new(Wait::PAUSE, nil, seconds)
      end

      def pause?
        event == Wait::PAUSE
      end

      def waiting_for
        pause? ? Wait::PAUSE : "#{event}:#{key}"
      end
    end
    Wait::PAUSE = 'pause'
  end
end
