# frozen_string_literal: true

require 'mkit/container/registry'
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
    class Supervisor
      # settings: see Watchdog::DEFAULTS (tick, backoff_base, backoff_max, stable_after)
      def initialize(containers: Container::Registry.api.containers, settings: Watchdog.settings,
                     pods: -> { Pod.where(desired_state: Pod::RUNNING) },
                     creating: ->(pod) { WorkflowRun.creating_pod?(pod.name) })
        @containers = containers
        @settings = settings
        @backoff = Backoff.from(settings)
        @pods = pods
        @creating = creating
      end

      def start
        @thread ||= Thread.new { loop_ticks }
      end

      def stop
        @thread&.kill
        @thread = nil
      end

      def tick(now = Time.now)
        @pods.call.each { |pod| supervise(pod, now) }
      end

      private

      def loop_ticks
        loop do
          begin
            tick
          rescue StandardError => e
            MKItLogger.error("supervisor tick failed: #{e.message}")
          end
          sleep(@settings.dig('tick'))
        end
      end

      # a failing pod must not stop the others from being supervised
      def supervise(pod, now)
        if @containers.find(pod.name)&.running?
          settle(pod, now)
        else
          revive(pod, now)
        end
      rescue StandardError => e
        MKItLogger.error("supervisor could not handle pod #{pod.name}: #{e.message}")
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
