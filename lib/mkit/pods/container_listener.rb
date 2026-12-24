require 'mkit/status'
require 'mkit/container/registry'
require 'mkit/container/kernel_oom'
require 'mkit/pods/pod_reconciler'

module MKIt
  class StopThread < RuntimeError; end

  # Consumes the container runtime events and keeps pods and services in sync. Each time the runtime comes up (an epoch
  # of MKIt::RuntimeHealth) it reconciles the pods and follows the event stream.
  class ContainerListener
    RECONNECT_DELAY = 2
    # container actions that only require the service status to be recomputed
    STATUS_ACTIONS = %i[kill stop].freeze
    # lines of the container output reported when it fails
    FAILURE_LOG_LINES = 20
    # exit codes of a process ended by SIGKILL / SIGTERM (e.g. stop, kill, oom)
    SIGNAL_EXIT_CODES = [137, 143].freeze

    # runtime: MKIt::RuntimeHealth, which says when the runtime comes up (an epoch begins)
    # kernel_oom: says whether the kernel killed a container for its memory (what the runtime does not always tell)
    def initialize(runtime:, api: Container::Registry.api, reconciler: PodReconciler.new(containers: api.containers),
                   kernel_oom: Container::KernelOom.new)
      @api = api
      @kernel_oom = kernel_oom
      @reconciler = reconciler
      @runtime = runtime
      @queue = Queue.new
      @epochs = []
    end

    def enqueue(event)
      @queue << event
    end

    def start
      @consumer.run if register_consumer
      @runtime.on_up { |epoch| begin_epoch(epoch) }
      begin_epoch(@runtime.epoch) if @runtime.up? # it was up before this listened
    end

    def stop
      @stream&.kill
      @consumer&.raise StopThread.new
      MKItLogger.info("container listener stopped")
    end

    private

    def parse_message(event)
      MKItLogger.info("container event received: #{event}")
      case event.kind
      when :container then on_container_event(event)
      when :network then on_network_event(event)
      else MKItLogger.info("\t#{event.kind} #{event.action} <<unknown>>")
      end
    end

    def on_container_event(event)
      pod = Pod.find_by(name: event.container_name)
      return unknown_pod(event, event.container_name) if pod.nil?

      case event.action
      when :create then pod_created(pod, event.container_id)
      when :start then pod_started(pod, event.container_id)
      when :die then pod_died(pod, event)
      when :destroy then pod_gone(pod)
      when :oom then pod_out_of_memory(pod)
      when *STATUS_ACTIONS then pod.service.update_status!
      else MKItLogger.debug("\t#{event.kind} #{event.action} <<TODO>>")
      end
    end

    def pod_created(pod, container_id)
      pod.pod_id = container_id
      pod.status = MKIt::Status::CREATED
      pod.save
      pod.service.update_status!
    end

    # the container runs: its network is up and the ip is known
    def pod_started(pod, container_id)
      pod.pod_id = container_id
      pod.mark_started
      pod.sync(@api.containers.find(container_id))
      pod.save
      pod.service.update_status!
    end

    # the container was removed: the pod no longer has an address nor takes part in the proxy config
    def pod_gone(pod)
      pod.sync(nil)
      pod.service.update_status!
    end

    def pod_out_of_memory(pod)
      MKItLogger.error("pod #{pod.name} ran out of memory (see its memory limit in resources)")
      pod.note_exit('oom', force: true)
    end

    # the container ended: it is no longer live nor ready
    def pod_died(pod, event)
      info = @api.containers.find(event.container_id)
      code = event.exit_code || info&.exit_code
      oom = out_of_memory?(code, info, event.container_id)
      report_exit(pod, code, info, oom)
      pod.note_exit(oom ? 'oom' : exit_reason(code), force: oom)
      pod.mark_exited(code)
      pod.sync(info)
      pod.service.update_status!
    end

    # the runtime said so, or the container was killed (137) and the kernel log says it was for its memory
    def out_of_memory?(code, info, container_id)
      return true if info&.oom_killed?

      code.to_i == 137 && @kernel_oom.killed?(container_id)
    end

    # what a container that ended by itself says of why: a code that is not 0 (crash) or 0 (a process that ended). Whoever
    # stopped it (a probe, mkit) noted it first and keeps the reason; out of memory wins over them.
    def exit_reason(code)
      code.to_i.zero? ? 'exit' : 'crash'
    end

    # Explains why a container ended: exit code, oom, runtime error and its last output.
    def report_exit(pod, code, info, oom)
      return MKItLogger.info("pod #{pod.name} exited with code 0") if code.to_i.zero? && !oom

      message = exit_message(pod, code, info, oom)
      SIGNAL_EXIT_CODES.include?(code) && !oom ? MKItLogger.warn(message) : MKItLogger.error(message)
    end

    def exit_message(pod, code, info, oom)
      lines = ["pod #{pod.name} died with exit code #{code}"]
      lines << 'killed for passing its memory limit: out of memory' if oom
      lines << "runtime error: #{info.error}" if info&.error
      output = last_output(pod.name)
      lines << "last output:\n#{output}" unless output.empty?
      lines.join("\n\t")
    end

    def last_output(name)
      text = @api.containers.logs(name, tail: FAILURE_LOG_LINES).to_s.strip
      text.lines.map { |line| "\t\t#{line.chomp}" }.join("\n")
    rescue Container::Error => e
      MKItLogger.debug("could not read the output of #{name}: #{e.message}")
      ''
    end

    # only connect events of a container matter; network create/destroy carry no container
    def on_network_event(event)
      return unless event.action == :connect && event.container_id

      info = @api.containers.find(event.container_id)
      return unknown_pod(event, event.container_id) if info.nil?

      pod = Pod.find_by(name: info.name)
      return unknown_pod(event, info.name) if pod.nil?

      pod_connected(pod, event, info)
    end

    # connecting before the container starts yields no ip yet, the start event handles it
    def pod_connected(pod, event, info)
      MKItLogger.info("network #{event.action} received for pod #{pod.name}")
      pod.sync(info)
    end

    def unknown_pod(event, reference)
      MKItLogger.warn("container event #{event} received, but I don't know anything about pod #{reference}")
    end

    def register_consumer
      return false unless @consumer.nil?

      @consumer = Thread.new do
        running = true
        while running
          begin
            parse_message(@queue.pop)
          rescue StopThread
            running = false
            MKItLogger.info("container consumer ended")
          rescue => e
            MKItLogger.error("error while consuming container event: #{e}", e.message, e.backtrace.join("\n"))
          end
        end
      end
      true
    end

    # The runtime is up (a new epoch): in a thread of its own, the one that told us must not wait for the reconcile
    def begin_epoch(epoch)
      @epochs << Thread.new { run_epoch(epoch) }
    end

    # What happened while the runtime was away is recovered by reconciling the pods. What happens from now until the
    # stream is up, and while the reconcile reads the state, is asked from the runtime (since): replayed, not lost.
    # The runtime answers the stream only with its first event, so there is no signal of when it is up.
    def run_epoch(epoch)
      since = Time.now
      open_stream(epoch, since)
      reconcile_until_done(epoch)
    end

    def open_stream(epoch, since)
      @stream&.kill
      @stream = Thread.new { follow(epoch, since) }
    end

    # `lost` is not in an ensure: a thread that is killed (the daemon is stopping, or the stream is replaced) runs its
    # ensure to the end, and `lost` loops for as long as the epoch is current: the process would never exit.
    def follow(epoch, since)
      read_events(since)
      lost(epoch)
    end

    def read_events(since)
      @api.events.each(since: since) { |event| enqueue event }
      MKItLogger.warn('container event stream closed')
    rescue StandardError => e
      MKItLogger.warn("container event stream error: #{e.message}")
    end

    # The stream of this epoch is gone. If the runtime answers it was away and back (a quick restart that the probes did
    # not see): another epoch. If not, the probes will say it is down, and its coming back opens one.
    def lost(epoch)
      while @runtime.current?(epoch)
        sleep(RECONNECT_DELAY)
        break @runtime.new_epoch if runtime_answers?
      end
    end

    # The probe can fail for what is not the runtime (no thread to make, a timeout): that is not an answer, and it must
    # not end the thread that is the only one that brings the stream back.
    def runtime_answers?
      @runtime.check
    rescue StandardError => e
      MKItLogger.warn("could not probe the runtime: #{e.message}")
      false
    end

    # Until every pod was read: the pods are in line with the runtime only then, and only if the epoch is still the one
    # in course (a result of an epoch that is over was read from a runtime that is not the same).
    def reconcile_until_done(epoch)
      while @runtime.current?(epoch)
        return @runtime.reconciled(epoch) if reconcile && @reconciler.failures.zero?

        sleep(RECONNECT_DELAY)
      end
    end

    def reconcile
      @reconciler.call
      true
    rescue StandardError => e
      MKItLogger.warn("could not reconcile the pods: #{e.message}")
      false
    end
  end
end
