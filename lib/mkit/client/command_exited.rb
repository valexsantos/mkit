# frozen_string_literal: true

module MKIt
  # The command that `mkit exec` ran ended with an exit code that is not 0: mkit ends with the same code.
  class CommandExited < StandardError
    attr_reader :status

    def initialize(status)
      super("the command exited with #{status}")
      @status = status
    end
  end
end
