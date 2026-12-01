# frozen_string_literal: true

module MKIt
  module Workflow
    # Raised by a step that must not go on, because what the workflow was for no longer holds (e.g. the service was
    # stopped). It is not a failure: nothing is retried, the failure hook is not called, and what was done is undone.
    class Cancel < StandardError; end
  end
end
