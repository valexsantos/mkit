module MKIt
  # Entry point of the destroy_pod_saga jobs: starts the destroy_pod workflow.
  class DestroyPodSaga < ASaga
    def initialize(engine: System[:workflow_engine])
      @engine = engine
      super()
    end

    def topics
      %w{destroy_pod_saga}
    end

    #
    # destroy_pod_saga:
    #
    # payload:
    #  * pod_name
    #  * pod.id
    #
    def do_the(job)
      MKItLogger.info("#{self.class} <#{job.topic}> #{job.inspect}....")
      @engine.start('destroy_pod', { 'pod_name' => job.data['pod_name'] }, service_id: job.service_id)
    end
  end
end
