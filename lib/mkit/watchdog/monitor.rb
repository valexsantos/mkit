# frozen_string_literal: true

require 'mkit/container/registry'
require 'mkit/watchdog/result'
require 'mkit/watchdog/tracker'
require 'mkit/watchdog/http_check'
require 'mkit/watchdog/cmd_check'
require 'mkit/watchdog/settings'

module MKIt
  module Watchdog
    # Runs the liveness / readiness probes of the live pods.
    #
    # Every tick looks for the probes that are due, runs them (in parallel, they only touch the network) and
    # applies the outcome changes to the pod: the readiness decides whether the pod is in the proxy, a failing
    # liveness restarts the container. The restarts are spaced out with a backoff, so a container that keeps
    # failing does not restart in a loop.
    #
    # The trackers live in memory: they begin again with every run of the container, and after a daemon restart.
    class Monitor
      # settings: see Watchdog::DEFAULTS (tick, backoff_base, backoff_max)
      def initialize(containers: Container::Registry.api.containers, checks: nil, pods: -> { live_pods },
                     known_ids: -> { Pod.pluck(:id) }, settings: Watchdog.settings)
        @containers = containers
        @settings = settings
        @checks = checks || { 'http' => HttpCheck.new, 'cmd' => CmdCheck.new(containers: containers) }
        @pods = pods
        @known_ids = known_ids
        @runs = {} # pod id => { started_at:, trackers: { kind => Tracker } }
        @restarts = Hash.new(0) # pod id => liveness restarts in a row
      end

      def start
        @thread ||= Thread.new { loop_ticks }
      end

      def stop
        @thread&.kill
        @thread = nil
      end

      def tick(now = Time.now)
        pods = @pods.call.to_a
        forget_gone(pods)
        forget_destroyed
        due = pods.flat_map { |pod| due_probes(pod, now) }
        run(due).each { |pod, probe, tracker, result| apply(pod, probe, tracker, result, now) }
      end

      private

      def live_pods
        Pod.where(live: true).includes(service: :probes)
      end

      def loop_ticks
        loop do
          begin
            tick
          rescue StandardError => e
            MKItLogger.error("watchdog tick failed: #{e.message}")
          end
          sleep(@settings.dig('tick'))
        end
      end

      def forget_gone(pods)
        ids = pods.map(&:id)
        @runs.delete_if { |id, _| !ids.include?(id) }
      end

      # the restart count outlives a stopped pod (the backoff needs it), not a destroyed one
      def forget_destroyed
        return if @restarts.empty?

        ids = @known_ids.call
        @restarts.delete_if { |id, _| !ids.include?(id) }
      end

      def due_probes(pod, now)
        probes = pod.service&.probes.to_a
        return [] if probes.empty?

        run = run_of(pod, now)
        probes.filter_map do |probe|
          tracker = (run[:trackers][probe.kind] ||= tracker_for(pod, probe, run[:started_at]))
          [pod, probe, tracker] if tracker.due?(now)
        end
      end

      # the trackers of a pod belong to one run of its container
      def run_of(pod, now)
        started_at = pod.started_at || now
        run = @runs[pod.id]
        return run if run && run[:started_at] == started_at

        @runs[pod.id] = { started_at: started_at, trackers: {} }
      end

      def tracker_for(pod, probe, started_at)
        delay = probe.kind == 'liveness' ? backoff(@restarts[pod.id]) : 0
        Tracker.new(probe, started_at: started_at, start_delay: delay)
      end

      def backoff(restarts)
        restarts.zero? ? 0 : [@settings.dig('backoff_base') * (2**(restarts - 1)), @settings.dig('backoff_max')].min
      end

      def run(due)
        due.map { |pod, probe, tracker| Thread.new { [pod, probe, tracker, check(pod, probe)] } }.map(&:value)
      end

      def check(pod, probe)
        @checks.fetch(probe.probe_type).call(pod, probe)
      rescue StandardError => e
        Result.fail("probe error: #{e.message}")
      end

      def apply(pod, probe, tracker, result, now)
        change = tracker.record(result, now)
        return if change.nil?

        healthy = change == :healthy
        kind = probe.kind.to_sym
        MKItLogger.info("pod #{pod.name} #{kind} #{change}#{": #{tracker.last_message}" unless healthy}")
        pod.apply_probe(kind, healthy, tracker.last_message)
        restart(pod) if kind == :liveness && !healthy
        @restarts[pod.id] = 0 if kind == :liveness && healthy
        pod.sync(@containers.find(pod.name))
      end

      def restart(pod)
        @restarts[pod.id] += 1
        MkitJob.publish(topic: :restart_pod, service_id: pod.service_id, pod_id: pod.id)
      end
    end
  end
end
