module MKIt
  # Entry point of the retire_pod_saga jobs: starts the retire_pod workflow.
  class RetirePodSaga < ASaga
    def initialize(engine: System[:workflow_engine])
      @engine = engine
      super()
    end

    def topics
      %w{retire_pod_saga}
    end

    #
    # retire_pod_saga:
    #
    # payload:
    #  * old_pod_id (the pod to retire)
    #
    def do_the(job)
      MKItLogger.info("#{self.class} <#{job.topic}> #{job.inspect}....")
      context = { 'old_pod_id' => job.data['old_pod_id'], 'service_id' => job.service_id }
      @engine.start('retire_pod', context, service_id: job.service_id)
    end
  end
end
