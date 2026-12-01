# frozen_string_literal: true

require 'mkit/workflow/wait'
require 'mkit/workflow/cancel'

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
    # `wait_for(event, key, timeout:)` to park the workflow until that event is signalled, or `pause(seconds)` to
    # park it for a while. A step that raises
    # fails the workflow: the steps already done are compensated, newest first. Steps must be idempotent, a step
    # (or a compensation) may run again after a restart.
    #
    # A step may declare `retries:` and `backoff:` (seconds, doubled on each attempt): when it raises it is run
    # again later and the workflow is compensated only when the retries are used up. What it does not declare
    # comes from mkit.workflow.defaults, and mkit.workflow.steps overrides both (see Workflow::DEFAULTS).
    #
    # A step that finds that the workflow no longer makes sense raises `MKIt::Workflow::Cancel`: what was done is
    # undone, with no retries and no failure hook.
    #
    # When a step fails for good (no retries left) the engine calls `failed(context, error)` before compensating:
    # a definition overrides it to record the failure where it is seen.
    class Definition
      Step = Struct.new(:name, :action, :compensation, :retries, :backoff)

      class << self
        def workflow_name(name = nil)
          @workflow_name = name unless name.nil?
          @workflow_name
        end

        def steps
          @steps ||= []
        end

        def step(name, compensate: nil, retries: nil, backoff: nil, &action)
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

      def failed(_context, _error); end

      def undo_step(step, context)
        send(step.compensation, context) if step.compensation
      end

      protected

      def wait_for(event, key, timeout:)
        Wait.new(event, key, timeout)
      end

      # parks the workflow for `seconds` without holding a thread, then goes on with the next step (it is not a
      # failure: nothing is compensated). The resolution is mkit.workflow.timer_interval.
      def pause(seconds)
        Wait.pause(seconds)
      end
    end
  end
end
