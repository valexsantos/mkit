require 'mkit/container/registry'
require 'mkit/container/errors'

module MKIt
  # Brings the pods (container id, ip, dns, live/ready state) and the proxy config back in sync with the containers.
  #
  # Needed when events may have been lost: on startup and every time the event stream is
  # reestablished (the runtime restarted, the socket dropped).
  # A service whose pods changed (ip or ready) gets a single update_proxy_config job, however many of its pods changed.
  class PodReconciler
    # how many pods could not be read from the runtime in the last call: the pods are not all in line with it
    attr_reader :failures

    def initialize(containers: Container::Registry.api.containers)
      @containers = containers
      @failures = 0
    end

    # returns the services whose proxy config was refreshed
    def call
      changed = {}
      @failures = 0
      Pod.all.each do |pod|
        service = pod.service
        next if service.nil?

        changed[service.id] = service if sync(pod)
      end
      changed.each_value { |service| refresh(service) }
      MKItLogger.info("pods reconciled, #{changed.size} service(s) with a new proxy config")
      changed.values
    end

    private

    # true when the proxy config of the pod's service must be refreshed (ip or ready changed)
    def sync(pod)
      info = @containers.find(pod.name)
      changed = pod.sync(info, notify: false)
      pod.update!(pod_id: info.id) if info && pod.pod_id != info.id
      changed
    rescue Container::Error => e
      MKItLogger.warn("could not reconcile pod #{pod.name}: #{e.message}")
      @failures += 1
      false
    end

    def refresh(service)
      MkitJob.publish(topic: :update_proxy_config, service_id: service.id)
      service.update_status!
    end
  end
end
