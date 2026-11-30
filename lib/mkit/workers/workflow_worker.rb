# frozen_string_literal: true

module MKIt
  # Executes the workflows in the job thread: runs the ones that were queued (workflow_run: a restart, a
  # timeout) and resumes the ones waiting for an event (workflow_signal).
  class WorkflowWorker < AWorker
    def initialize(engine: System[:workflow_engine])
      @engine = engine
      super()
    end

    def topics
      %w[workflow_run workflow_signal]
    end

    def do_the(job)
      data = job.data
      case job.topic.to_sym
      when :workflow_run
        @engine.advance(data['workflow_id'])
      when :workflow_signal
        resumed = @engine.signal(data['event'], data['key'])
        MKItLogger.info("signal #{data['event']}:#{data['key']} resumed #{resumed} workflow(s)")
      end
    end
  end
end
