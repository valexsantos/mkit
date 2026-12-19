# frozen_string_literal: true

require 'mkit/app/model/workflow_run'
require 'mkit/workflow/wait'
require 'mkit/workflow/settings'
require 'mkit/container/errors'

module MKIt
  module Workflow
    # Runs the workflow definitions and keeps their state in WorkflowRun, so they survive a restart and can
    # wait for events without holding a thread.
    #
    # Everything that executes steps (start, advance, signal) is meant to run in the job thread; the timer only
    # flags the expired workflows (expire) and queues them, a `workflow_run` job compensates them.
    class Engine
      # How often a step is tried again, and how long to wait: delay(n) doubles on each attempt
      RetryPolicy = Struct.new(:retries, :backoff) do
        def delay(attempt)
          backoff * (2**(attempt - 1))
        end
      end

      def initialize(definitions:, clock: -> { Time.now }, settings: Workflow.settings)
        @definitions = definitions.to_h { |definition| [definition.name, definition] }
        @clock = clock
        @settings = settings
      end

      # Creates the execution and runs it until it ends or parks.
      def start(name, context = {}, service_id: nil)
        @definitions.fetch(name)
        run = WorkflowRun.create!(name: name, status: WorkflowRun::RUNNING, context: context, service_id: service_id)
        advance(run.id)
        run
      end

      # Runs a workflow from where it is (also after a restart); does nothing for a waiting or finished one.
      def advance(id)
        run = WorkflowRun.find(id)
        loop do
          case run.status
          when WorkflowRun::RUNNING then forward(run)
          when WorkflowRun::COMPENSATING then backward(run)
          else break
          end
        end
        run
      end

      # Resumes the workflows waiting for the event; returns how many.
      def signal(event, key)
        waiting = WorkflowRun.where(status: WorkflowRun::WAITING, waiting_for: "#{event}:#{key}").to_a
        waiting.each do |run|
          run.update!(status: WorkflowRun::RUNNING, step_index: run.step_index + 1, waiting_for: nil, wait_until: nil)
          advance(run.id)
        end
        waiting.size
      end

      # Flags the workflows that waited too long: they will be compensated by a `workflow_run` job.
      # The step that parked already ran, so it is compensated too.
      def expire(now = @clock.call)
        expired = due_waits(now).reject { |run| run.waiting_for == Wait::PAUSE }
        expired.each do |run|
          run.update!(status: WorkflowRun::COMPENSATING, error: "timed out waiting for #{run.waiting_for}",
                      waiting_for: nil, wait_until: nil)
          queue(run)
        end
        expired
      end

      # Sends the workflows of a service that are parked (waiting for an event, or pausing) to be undone, the step
      # that parked included: a `workflow_run` job does it. The ones that are running give up by themselves, at the
      # step that raises Cancel. Returns the ones it flagged.
      def cancel(name, service_id:)
        parked = WorkflowRun.where(name: name, service_id: service_id, status: WorkflowRun::WAITING).to_a
        parked.each do |run|
          run.update!(status: WorkflowRun::COMPENSATING, error: 'cancelled', waiting_for: nil, wait_until: nil)
          queue(run)
        end
        parked
      end

      # Queues the workflows whose pause is over: they go on with the next step in a `workflow_run` job.
      def wake_due(now = @clock.call)
        over = due_waits(now).select { |run| run.waiting_for == Wait::PAUSE }
        over.each do |run|
          run.update!(status: WorkflowRun::RUNNING, step_index: run.step_index + 1, waiting_for: nil, wait_until: nil)
          queue(run)
        end
        over
      end

      # Queues the retries whose backoff has elapsed: the step runs again in a `workflow_run` job.
      def retry_due(now = @clock.call)
        due = WorkflowRun.where(status: WorkflowRun::RETRYING).where('wait_until <= ?', now).to_a
        due.each do |run|
          run.update!(status: WorkflowRun::RUNNING, wait_until: nil)
          queue(run)
        end
        due
      end

      # After a restart: queues the workflows that were running or compensating.
      def resume_all
        WorkflowRun.where(status: WorkflowRun::UNFINISHED).each { |run| queue(run) }
      end

      private

      def due_waits(now)
        WorkflowRun.where(status: WorkflowRun::WAITING).where('wait_until <= ?', now).to_a
      end

      def queue(run)
        MkitJob.publish(topic: :workflow_run, service_id: run.service_id, data: { 'workflow_id' => run.id })
      end

      def definition(run)
        @definitions.fetch(run.name)
      end

      def forward(run)
        step = definition(run).steps[run.step_index]
        return finish(run, WorkflowRun::COMPLETED) if step.nil?

        result = definition(run).run_step(step, run.context)
        return park(run, result) if result.is_a?(Wait)

        run.step_index += 1
        run.attempts = 0
        run.save_context
      rescue StandardError => e
        step_raised(run, step, e)
      end

      # a step that gives up (Cancel) is undone quietly, any other error is a failure (retried, then undone)
      def step_raised(run, step, error)
        raise error if error.is_a?(Container::RuntimeDown) # not a failure of the step: the job comes back to it

        error.is_a?(Cancel) ? cancelled(run, step, error) : step_failed(run, step, error)
      end

      # the workflow no longer makes sense: the steps before this one are undone, no retries, nothing failed
      def cancelled(run, step, error)
        MKItLogger.info("workflow #{run.name}##{run.id} cancelled at step #{step&.name}: #{error.message}")
        run.update!(status: WorkflowRun::COMPENSATING, step_index: run.step_index - 1,
                    error: "cancelled: #{error.message}")
      end

      def step_failed(run, step, error)
        MKItLogger.error("workflow #{run.name}##{run.id} failed at step #{step&.name}: #{error.message}")
        policy = step && retry_policy(run, step)
        return schedule_retry(run, step, policy, error) if policy && run.attempts < policy.retries

        # the step that failed is not undone, the ones before it are
        run.update!(status: WorkflowRun::COMPENSATING, step_index: run.step_index - 1, error: error.message)
        notify_failed(run, error)
      end

      # a hook that raises must not stop the compensation
      def notify_failed(run, error)
        definition(run).failed(run.context, error)
      rescue StandardError => e
        MKItLogger.error("workflow #{run.name}##{run.id} failure hook failed: #{e.message}")
      end

      # the step's entry in the configuration, else what its definition declares, else the configured defaults
      def retry_policy(run, step)
        configured = @settings.dig('steps', run.name, step.name.to_s) || {}
        RetryPolicy.new(configured['retries'] || step.retries || @settings.dig('defaults', 'retries'),
                        configured['backoff'] || step.backoff || @settings.dig('defaults', 'backoff'))
      end

      def schedule_retry(run, step, policy, error)
        run.attempts += 1
        delay = policy.delay(run.attempts)
        MKItLogger.warn("workflow #{run.name}##{run.id} retries #{step.name} in #{delay}s (#{run.attempts}/#{policy.retries})")
        run.update!(status: WorkflowRun::RETRYING, wait_until: @clock.call + delay, error: error.message)
      end

      def park(run, wait)
        run.status = WorkflowRun::WAITING
        run.waiting_for = wait.waiting_for
        run.wait_until = @clock.call + wait.timeout
        run.save_context
      end

      def backward(run)
        step = run.step_index.negative? ? nil : definition(run).steps[run.step_index]
        return finish(run, run.compensation_failed ? WorkflowRun::FAILED : WorkflowRun::COMPENSATED) if step.nil?

        undo(run, step)
        run.step_index -= 1
        run.save_context
      end

      # a compensation that fails does not stop the others
      def undo(run, step)
        definition(run).undo_step(step, run.context)
      rescue Container::RuntimeDown
        raise # the compensation was not tried: the job comes back to it
      rescue StandardError => e
        MKItLogger.error("workflow #{run.name}##{run.id} could not undo step #{step.name}: #{e.message}")
        run.compensation_failed = true
      end

      def finish(run, status)
        run.update!(status: status)
        MKItLogger.info("workflow #{run.name}##{run.id} #{status.downcase}")
      end
    end
  end
end
