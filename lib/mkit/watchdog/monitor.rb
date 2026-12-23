# frozen_string_literal: true

require 'mkit/container/registry'
require 'mkit/ticker'
require 'mkit/watchdog/result'
require 'mkit/watchdog/tracker'
require 'mkit/watchdog/http_check'
require 'mkit/watchdog/cmd_check'
require 'mkit/watchdog/tcp_check'
require 'mkit/watchdog/settings'

module MKIt
  module Watchdog
    # Runs the liveness / readiness probes of the live pods.
    #
    # Every tick looks for the probes that are due, runs them (in parallel, they only touch the network) and
    # applies the outcome changes to the pod: the readiness decides whether the pod is in the proxy, a failing
    # liveness halts the container. While the startup probe of a pod has not passed only it runs (failing it
    # halts the container too); afterwards it is left alone. It only observes: the Supervisor starts the pod again (with its backoff), the
    # same as for a container that died by itself.
    #
    # The trackers live in memory: they begin again with every run of the container, and after a daemon restart.
    class Monitor
      # the probes whose failure halts the container
      HALTING = %i[startup liveness].freeze

      # settings: see Watchdog::DEFAULTS (tick)
      def initialize(containers: Container::Registry.api.containers, checks: nil, pods: -> { live_pods },
                     settings: Watchdog.settings, ready: -> { true }, runtime_answers: -> { true })
        @containers = containers
        @ready = ready
        @runtime_answers = runtime_answers
        @settings = settings
        @checks = checks || { 'http' => HttpCheck.new, 'tcp' => TcpCheck.new, 'cmd' => CmdCheck.new(containers: containers) }
        @pods = pods
        @runs = {} # pod id => { started_at:, trackers: { kind => Tracker } }
      end

      # the loop that runs #tick every settings.tick seconds (start / stop it, ask when it last ticked)
      def ticker
        @ticker ||= Ticker.new(name: 'watchdog', interval: @settings.dig('tick')) { tick }
      end

      def start
        ticker.start
      end

      def stop
        ticker.stop
      end

      # Does nothing while the daemon is not ready: the pods it knows may not be the ones that run, and a probe that fails
      # then says nothing of the pod. The trackers are kept: they go on when it is ready again.
      def tick(now = Time.now)
        return unless @ready.call

        pods = @pods.call.to_a
        forget_gone(pods)
        due = pods.flat_map { |pod| due_probes(pod, now) }
        answers = nil
        run(due).each do |pod, probe, tracker, result|
          # a probe that fails says nothing of the pod while the runtime does not answer (the probes of the runtime have
          # not yet said it is away): it is not counted, and runs again at the next tick
          answers = @runtime_answers.call if answers.nil? && !result.ok?
          next if !result.ok? && !answers

          apply(pod, probe, tracker, result, now)
        end
      rescue Container::RuntimeDown => e
        MKItLogger.warn("watchdog stopped, the container runtime is away: #{e.message}")
      end

      private

      def live_pods
        Pod.where(live: true).includes(service: :probes)
      end

      def forget_gone(pods)
        ids = pods.map(&:id)
        @runs.delete_if { |id, _| !ids.include?(id) }
      end

      def due_probes(pod, now)
        probes = active_probes(pod)
        return [] if probes.empty?

        run = run_of(pod, now)
        probes.filter_map do |probe|
          tracker = (run[:trackers][probe.kind] ||= tracker_for(pod, probe, run[:started_at]))
          [pod, probe, tracker] if tracker.due?(now)
        end
      end

      # the startup probe alone until it passes, then the others
      def active_probes(pod)
        probes = pod.service&.probes.to_a
        probes.select { |probe| (probe.kind == 'startup') == !pod.startup_ok }
      end

      # the trackers of a pod belong to one run of its container
      def run_of(pod, now)
        started_at = pod.started_at || now
        run = @runs[pod.id]
        return run if run && run[:started_at] == started_at

        @runs[pod.id] = { started_at: started_at, trackers: {} }
      end

      def tracker_for(_pod, probe, started_at)
        Tracker.new(probe, started_at: started_at)
      end

      def run(due)
        due.map { |pod, probe, tracker| Thread.new { [pod, probe, tracker, check(pod, probe)] } }.map(&:value)
      end

      def check(pod, probe)
        @checks.fetch(probe.probe_type).call(pod, probe)
      rescue Container::RuntimeDown
        raise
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
        halt(pod, kind) if HALTING.include?(kind) && !healthy
        pod.sync(@containers.find(pod.name))
      end

      # the reason is noted now: the container ends later, and the restart counts the reason the probe gave
      def halt(pod, kind)
        pod.note_exit(kind.to_s)
        MkitJob.publish(topic: :halt_pod, service_id: pod.service_id, pod_id: pod.id)
      end
    end
  end
end
