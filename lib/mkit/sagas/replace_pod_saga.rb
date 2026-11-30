module MKIt
  # Entry point of the replace_pod_saga jobs: starts the replace_pod workflow.
  class ReplacePodSaga < ASaga
    def initialize(engine: System[:workflow_engine])
      @engine = engine
      super()
    end

    def topics
      %w{replace_pod_saga}
    end

    #
    # replace_pod_saga:
    #
    # payload:
    #  * pod_name (the new pod)
    #  * old_pod_id
    #
    def do_the(job)
      MKItLogger.info("#{self.class} <#{job.topic}> #{job.inspect}....")
      context = { 'pod_name' => job.data['pod_name'], 'old_pod_id' => job.data['old_pod_id'],
                  'service_id' => job.service_id }
      @engine.start('replace_pod', context, service_id: job.service_id)
    end
  end
end
