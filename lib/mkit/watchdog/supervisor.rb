# frozen_string_literal: true

require 'mkit/container/registry'
require 'mkit/container/errors'
require 'mkit/ticker'
require 'mkit/watchdog/settings'
require 'mkit/watchdog/backoff'

module MKIt
  module Watchdog
    # Starts again the pods that should be running but whose container is down (crash, kill, oom).
    #
    # Level triggered: every tick it compares what the pod should be doing (desired_state, written by Pod#start /
    # Pod#stop) with its container, so it does not depend on events that may have been lost. It is separate from
    # the Monitor: a slow probe does not delay a restart. The restarts are spaced with the watchdog backoff (the
    # first is immediate); a pod that stays up for stable_after seconds starts over. A pod is never given up on.
    #
    # It also asks for the replicas of the services wanted running to be settled (a pod removed or lost is
    # replaced by a new one; the ones in excess, after a scale down, are retired): as a rollout_next job, which runs in the line of the jobs of its service, so it cannot
    # cross a start, a stop or a rollout of that service. At most one is waiting for each service.
    class Supervisor
      # settings: see Watchdog::DEFAULTS (tick, backoff_base, backoff_max, stable_after)
      def initialize(containers: Container::Registry.api.containers, settings: Watchdog.settings,
                     pods: -> { Pod.where(desired_state: Pod::RUNNING) },
                     creating: ->(pod) { WorkflowRun.creating_pod?(pod.name) },
                     services: -> { Service.where(desired_state: Service::RUNNING) },
                     ready: -> { true })
        @containers = containers
        @ready = ready
        @settings = settings
        @backoff = Backoff.from(settings)
        @pods = pods
        @creating = creating
        @services = services
      end

      # the loop that runs #tick every settings.tick seconds (start / stop it, ask when it last ticked)
      def ticker
        @ticker ||= Ticker.new(name: 'supervisor', interval: @settings.dig('tick')) { tick }
      end

      def start
        ticker.start
      end

      def stop
        ticker.stop
      end

      # Does nothing while the daemon is not ready (the runtime is away, or the pods were not brought in line with it
      # yet): what it knows of the pods is stale, and a pod that cannot be looked at is not a pod that is down.
      def tick(now = Time.now)
        return unless @ready.call

        @pods.call.each { |pod| supervise(pod, now) }
        @services.call.each { |service| repair(service) }
      rescue Container::RuntimeDown => e
        # the runtime went away in the middle (the probes have not said so yet): the other pods would fail the same way
        MKItLogger.warn("supervisor stopped, the container runtime is away: #{e.message}")
      end

      private

      # a failing pod must not stop the others from being supervised
      def supervise(pod, now)
        if @containers.find(pod.name)&.running?
          settle(pod, now)
        else
          revive(pod, now)
        end
      rescue Container::RuntimeDown
        raise
      rescue StandardError => e
        MKItLogger.error("supervisor could not handle pod #{pod.name}: #{e.message}")
      end

      # a failing service must not stop the others from being repaired
      def repair(service)
        return unless service.replicas_off?
        return if MkitJob.pending?(:rollout_next, service.id)

        MkitJob.publish(topic: :rollout_next, service_id: service.id)
      rescue StandardError => e
        MKItLogger.error("supervisor could not complete the replicas of a service: #{e.message}")
      end

      def settle(pod, now)
        return unless pod.crash_count.positive? && pod.live && pod.started_at
        return if now - pod.started_at < @settings.dig('stable_after')

        pod.update!(crash_count: 0, next_restart_at: nil)
      end

      def revive(pod, now)
        return if pod.next_restart_at && now < pod.next_restart_at
        return if @creating.call(pod) # its container is being created (e.g. pulling the image): do not start another

        crashes = pod.crash_count + 1
        # recorded first: a start that fails must back off too; and only if the pod is still wanted running
        return unless pod.claim_restart(crashes, now + @backoff.seconds(crashes))

        MKItLogger.warn("pod #{pod.name} is down, starting it again (attempt #{crashes})")
        pod.start
      end
    end
  end
end
