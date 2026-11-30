module MKIt
  # Entry point of the create_pod_saga jobs: starts the create_pod workflow.
  class CreatePodSaga < ASaga
    def initialize(engine: System[:workflow_engine])
      @engine = engine
      super()
    end

    def topics
      %w{create_pod_saga}
    end

    #
    # create_pod_saga:
    #
    # payload:
    #  * pod_name
    #
    def do_the(job)
      MKItLogger.info("#{self.class} <#{job.topic}> #{job.inspect}....")
      @engine.start('create_pod', { 'pod_name' => job.data['pod_name'] }, service_id: job.service_id)
    end
  end
end
