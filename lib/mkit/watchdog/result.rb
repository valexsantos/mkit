# frozen_string_literal: true

module MKIt
  module Watchdog
    # Outcome of a single probe execution.
    Result = Struct.new(:ok, :message) do
      def self.pass
        new(true, nil)
      end

      def self.fail(message)
        new(false, message)
      end

      def ok?
        ok
      end
    end
  end
end
