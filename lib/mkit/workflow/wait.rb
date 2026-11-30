# frozen_string_literal: true

module MKIt
  module Workflow
    # What a step returns to park its workflow until an event arrives, or until the timeout.
    Wait = Struct.new(:event, :key, :timeout) do
      def waiting_for
        "#{event}:#{key}"
      end
    end
  end
end
