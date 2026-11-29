# frozen_string_literal: true

require 'mkit/workflow/wait'

module MKIt
  module Workflow
    # Base of the workflows: a name and an ordered list of steps, each one with an optional compensation.
    #
    #   class CreatePodWorkflow < MKIt::Workflow::Definition
    #     workflow_name 'create_pod'
    #
    #     step :run_container, compensate: :remove_container do |ctx|
    #       ...                       # runs in the instance: it has the dependencies given to the constructor
    #     end
    #
    #     def remove_container(ctx) ... end
    #   end
    #
    # A step gets the context (a hash with string keys, saved after each step) and may return
    # `wait_for(event, key, timeout:)` to park the workflow until that event is signalled. A step that raises
    # fails the workflow: the steps already done are compensated, newest first. Steps must be idempotent, a step
    # (or a compensation) may run again after a restart.
    #
    # A step may declare `retries:` (default 0) and `backoff:` (seconds, default 5, doubled on each attempt): when
    # it raises it is run again later and the workflow is compensated only when the retries are used up.
    class Definition
      DEFAULT_BACKOFF = 5
      Step = Struct.new(:name, :action, :compensation, :retries, :backoff) do
        # seconds to wait before the retry number `attempt` (1, 2, ...)
        def delay(attempt)
          backoff * (2**(attempt - 1))
        end
      end

      class << self
        def workflow_name(name = nil)
          @workflow_name = name unless name.nil?
          @workflow_name
        end

        def steps
          @steps ||= []
        end

        def step(name, compensate: nil, retries: 0, backoff: DEFAULT_BACKOFF, &action)
          steps << Step.new(name, action, compensate, retries, backoff)
        end
      end

      def name
        self.class.workflow_name
      end

      def steps
        self.class.steps
      end

      # returns what the step returned
      def run_step(step, context)
        instance_exec(context, &step.action)
      end

      def undo_step(step, context)
        send(step.compensation, context) if step.compensation
      end

      protected

      def wait_for(event, key, timeout:)
        Wait.new(event, key, timeout)
      end
    end
  end
end
