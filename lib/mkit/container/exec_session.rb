# frozen_string_literal: true

require 'delegate'
require 'mkit/container/errors'

module MKIt
  module Container
    # The stream of a command run in a container (what is read from it, what is written to it), that also says how the
    # command ended. `status` answers the exec of the runtime: { 'Running' => ..., 'ExitCode' => ... }.
    class ExecSession < SimpleDelegator
      ATTEMPTS = 10

      # wait: seconds between two questions, while the runtime still says the command is running
      def initialize(stream, status:, wait: 0.05)
        super(stream)
        @status = status
        @wait = wait
      end

      # the exit code, nil when the runtime does not say it (it is asked a few times: the stream may end a moment before)
      def exit_code
        ATTEMPTS.times do
          info = @status.call
          return nil if info.nil?
          return info['ExitCode'] unless info['Running']

          sleep(@wait)
        end
        nil
      rescue Container::Error
        nil
      end
    end
  end
end
