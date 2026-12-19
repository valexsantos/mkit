# frozen_string_literal: true

module MKIt
  module Container
    # Base error of the container runtime abstraction.
    class Error < StandardError
      attr_reader :status

      def initialize(message = nil, status: nil)
        super(message)
        @status = status
      end
    end

    # The runtime cannot be reached (it is not there, or nothing listens on its socket): what a job or a workflow
    # step that raises it needs is to wait, not to fail.
    class RuntimeDown < Error; end

    # A referenced resource (image, container...) does not exist.
    class NotFound < Error; end

    # A command executed inside a container returned a non zero exit code.
    class ExecFailed < Error; end
  end
end
