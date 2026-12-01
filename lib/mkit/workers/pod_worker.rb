#
module MKIt
  class PodWorker < AWorker

    # the jobs that act on the pod: when it is gone by the time they run (a rollout was cancelled, the pod was
    # destroyed) there is nothing to do, and that is not a failure
    NEEDS_POD = %i[start_pod stop_pod restart_pod halt_pod destroy_pod].freeze

    def topics
      %w{pod_network_connected pod_network_disconnected
          pod_unhealthy 
          start_pod stop_pod restart_pod halt_pod update_pod deploy_pod destroy_pod
          pod_ip_updated pod_destroyed
      }
    end

    def do_the(job)
      MKItLogger.info("#{self.class} <#{job.topic}> job #{job.inspect}....")
      pod = Pod.find_by(id: job.pod_id) unless job.pod_id.nil?
      return pod_gone(job) if pod.nil? && NEEDS_POD.include?(job.topic.to_sym)

      case job.topic.to_sym
      when :deploy_pod
        MKItLogger.warn("#{self.class} @deprecated job #{job.inspect}....")
      when :start_pod
        pod.start
      when :stop_pod
        pod.stop
      when :restart_pod
        pod.restart
      when :halt_pod
        pod.halt
      when :destroy_pod
        pod.stop
        pod.destroy
      when :pod_destroyed
        if Service.exists?(job.service_id)
          MkitJob.publish(topic: :update_proxy_config, service_id: job.service_id)
        end
      when :pod_ip_updated
        if Service.exists?(job.service_id)
          MkitJob.publish(topic: :update_proxy_config, service_id: job.service_id)
        end
        signal_ready(pod, job.pod_id, job.service_id)
      else
        MKItLogger.info("#{self.class} <<TODO>> job #{job.inspect}....")
      end
    end


    private

    def pod_gone(job)
      MKItLogger.info("#{self.class} <#{job.topic}>: pod #{job.pod_id} no longer exists, nothing to do")
    end

    # the workflows that wait for the pod (e.g. a rollout) go on when it becomes ready
    def signal_ready(pod, pod_id, service_id)
      return unless pod&.ready?

      MkitJob.publish(topic: :workflow_signal, service_id: service_id,
                      data: { 'event' => 'pod_ready', 'key' => pod_id.to_s })
    end
  end
end

