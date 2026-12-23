require 'mkit/container/registry'
require 'mkit/container/spec'
require 'mkit/app/model/service'
require 'mkit/status'

class Pod < ActiveRecord::Base
  belongs_to :service
  has_one    :dns_host, dependent: :destroy

  RUNNING = 'running'
  STOPPED = 'stopped'

  # crashes in a row (until it stays up for stable_after) from which a pod is said to be in a restart loop
  RESTART_LOOP_AT = 3

  before_destroy :clean_up

  # Updates the pod ip (and its dns) from the container info, publishing pod_ip_updated (which
  # refreshes the proxy config) when it changes. Does not wait.
  #  - container gone (info nil): the ip is cleared, the pod leaves the proxy config
  #  - container exists without ip in the service network (not started, stopped): the last ip is kept,
  #    a stopped pod still counts; the next container event brings the new one
  # The pod is saved before the job is published: the worker reads the ip from the database.
  # notify: false leaves the job to the caller (it must publish it, e.g. once per service)
  def sync_ip(info, notify: true)
    return self.ip if info && info.ip_on(self.service.pods_network).nil?

    new_ip = info&.ip_on(self.service.pods_network)
    return self.ip if new_ip == self.ip

    self.ip = new_ip
    self.save
    new_ip.nil? ? self.clear_dns : self.update_dns
    MkitJob.publish(topic: :pod_ip_updated, service_id: self.service.id, pod_id: self.id) if notify
    MKItLogger.info("pod #{self.name} ip updated [#{self.ip.inspect}]")
    self.ip
  end

  # Recomputes live / ready from the container info (nil: the container does not exist) and the probes,
  # and saves them.
  #  - live:  the container runs and its liveness probe (if any) passes
  #  - ready: live, has an ip (a stopped pod keeps its last ip but is not ready), its startup probe (if any)
  #           passed and its readiness probe (if any) passes, and it is not draining
  # Without probes the outcomes stay true, so this is the whole state.
  # Returns true when ready changed, i.e. when the proxy config must be refreshed.
  def sync_state(info)
    was_ready = self.ready
    self.live = info&.running? && self.liveness_ok ? true : false
    self.ready = self.live && !self.ip.to_s.empty? && self.startup_ok && self.readiness_ok && !self.draining
    self.ready_at = self.ready ? (self.ready_at || Time.now) : nil
    self.save if self.changed?
    was_ready != self.ready
  end

  # Brings the ip and the state of the pod in line with its container (nil: it does not exist).
  # Publishes pod_ip_updated (which refreshes the proxy config) once, when the ip or ready changed.
  # notify: false leaves the job to the caller (it must publish it, e.g. once per service).
  # Returns true when the proxy config must be refreshed.
  def sync(info, notify: true)
    previous_ip = self.ip
    sync_ip(info, notify: false)
    changed = sync_state(info) | (self.ip != previous_ip)
    MkitJob.publish(topic: :pod_ip_updated, service_id: self.service.id, pod_id: self.id) if changed && notify
    changed
  end

  # The container started: a start after the first one is a restart. The probes begin again: the pod
  # is not ready until its readiness probe (if the service has one) passes.
  def mark_started
    count_restart unless self.started_at.nil?
    self.started_at = Time.now
    self.liveness_ok = true
    self.draining = false # it serves again
    self.startup_ok = self.service&.probe(:startup).nil?
    self.readiness_ok = self.service&.probe(:readiness).nil?
    self.last_probe_error = nil
    self.creation_error = nil
    self.save
  end

  # Keeps the outcome of a probe (kind: :startup, :liveness or :readiness).
  def apply_probe(kind, healthy, message = nil)
    self["#{kind}_ok"] = healthy
    self.last_probe_at = Time.now
    self.last_probe_error = healthy ? nil : message
    self.save
  end

  # Stops the container and starts it again (it may be recreated if it no longer exists).
  # The pod stays wanted running in between, so the supervisor does not start it too.
  def restart
    halt
    self.start
  end

  def mark_exited(exit_code)
    self.update(last_exit_code: exit_code)
  end

  # why a container ended: a failed startup or liveness probe, the runtime saying it ran out of memory, an exit of its own
  # (a code that is not 0: crash; 0: exit), mkit stopping it (requested: stop, restart, a rollout) or nobody saw it
  EXIT_REASONS = %w[startup liveness oom crash exit requested unknown].freeze

  # Why the container ended (EXIT_REASONS), kept until the pod starts again: the first one noted counts, except that the
  # runtime saying it ran out of memory (force) wins over whatever stopped it after.
  def note_exit(reason, force: false)
    return if self.exit_reason && !force

    persisted? ? update_column(:exit_reason, reason) : self.exit_reason = reason
  end

  # A start after the first one: the restart counts, with the reason the container ended (unknown when nobody saw it).
  def count_restart
    self.restart_count += 1
    self.service&.count_restart(self.exit_reason || 'unknown')
    self.exit_reason = nil
  end

  # Seconds the pod took to be ready since its container started (nil while it is not ready).
  def time_to_ready
    return unless self.ready_at && self.started_at && self.ready_at >= self.started_at

    self.ready_at - self.started_at
  end

  # the dns server cannot answer with an empty address
  def clear_dns
    self.dns_host = nil
  end

  def update_dns
    self.dns_host ||= DnsHost.new(
      service: self.service,
      name:    "#{self.service.name}.internal",
      ip:      self.ip
    )
    self.dns_host.ip = self.ip
    self.dns_host.save
  end

  def set_status_from_container
    info = container
    self.status = if info.nil?
                    MKIt::Status::PENDING
                  elsif info.running?
                    MKIt::Status::RUNNING
                  else
                    MKIt::Status::STOPPED
                  end
    self.save
    self.status
  end

  def container_spec
    MKIt::Container::Spec.new(name: self.name, service: self.service)
  end

  # Starts the container; recreates it when it does not exist (e.g. removed with `docker rm`).
  def start
    want(RUNNING)
    info = container
    if info.nil?
      MKItLogger.warn("pod #{self.name} has no container, creating it")
      MkitJob.publish(topic: :create_pod_saga, service_id: self.service_id, data: { pod_name: self.name })
    elsif !info.running?
      containers.start(self.name)
    end
  end

  def stop
    want(STOPPED)
    halt
  end

  def wanted_running?
    desired_state == RUNNING
  end

  # Takes the right to restart the pod now: records the attempt only if the pod is still wanted running and nobody
  # else counted one since it was read (compare and set). False when the pod was stopped, destroyed or restarted by
  # someone else in the meantime: the caller must not start it.
  def claim_restart(crashes, next_restart_at)
    claimed = self.class.where(id: id, desired_state: RUNNING, crash_count: crash_count)
                  .update_all(crash_count: crashes, next_restart_at: next_restart_at)
    claimed == 1
  end

  # It ran before, should run, and is down: the supervisor is bringing it back (crash or failed liveness).
  def restarting?
    wanted_running? && !live && !started_at.nil?
  end

  # It keeps crashing: it is brought back again and again (the count starts over when it stays up long enough).
  def restart_loop?
    wanted_running? && crash_count >= RESTART_LOOP_AT
  end

  # Where the pod is in its life, derived from what we know (the status column is only written by the runtime
  # events): CREATING (never ran: image pull, container being created), FAILED (never ran, its container could not
  # be created: see creation_error), STARTING (runs, its startup probe has not
  # passed yet), RUNNING, RESTARTING, STOPPED.
  def phase
    return live && !startup_ok ? MKIt::Status::STARTING : MKIt::Status::RUNNING if live
    return creation_error ? MKIt::Status::FAILED : MKIt::Status::CREATING if started_at.nil?

    restarting? ? MKIt::Status::RESTARTING : MKIt::Status::STOPPED
  end

  # MKIt::Container::Info of the pod's container, nil when it does not exist
  def container
    containers.find(self.name)
  end

  def containers
    MKIt::Container::Registry.api.containers
  end

  # what the pod should be doing; written before acting, so a failure leaves the intent for the supervisor
  def want(state)
    update_column(:desired_state, state) if persisted? && desired_state != state
  end

  # Stops the container but keeps the pod wanted running: the supervisor starts it again (liveness failed).
  # The container has the time its service allows to exit before it is killed.
  def halt(reason = 'requested')
    note_exit(reason)
    containers.stop(self.name, **stop_options) if container&.running?
  end

  # Stops being sent traffic while the container runs on, so what it already has can finish: the proxy is refreshed
  # without it (it is still wanted running, the supervisor leaves it alone). Safe to repeat.
  def drain
    update!(draining: true, ready: false)
    MkitJob.publish(topic: :update_proxy_config, service_id: self.service.id)
  end

  # Takes it back (the workflow that drained it failed before it was stopped).
  def undrain
    return unless draining

    update!(draining: false)
    sync(container)
  end

  # how long a draining pod keeps serving before it is stopped
  def drain_seconds
    self.service.termination.drain_seconds
  end

  # the time to exit that the service allows, for the runtime (nothing: its own)
  def stop_options
    grace = self.service&.termination&.termination_grace_seconds
    grace.nil? ? {} : { timeout: grace }
  end

  # the pod is gone when the container is removed: the time it has to exit travels with the job
  def termination_data
    return { termination_grace_seconds: 0 } if @killed

    grace = self.service&.termination&.termination_grace_seconds
    grace.nil? ? {} : { termination_grace_seconds: grace }
  end

  # Removes the pod now: the container has no time to exit and the pod does not come back (the supervisor does not
  # revive what is not wanted running; the service gets a new pod in its place when it needs one).
  def kill!
    @killed = true
    destroy
  end

  def clean_up
    # before the container goes: the supervisor must not bring the pod back
    want(STOPPED)
    # stop and destroy pod
    MkitJob.publish(topic: :destroy_pod_saga,
                    service_id: self.service.id,
                    pod_id: self.id,
                    data: {pod_name: self.name}.merge(termination_data)
    )
  end

  def to_h
    {
      'name' => self.name,
      'ip' => self.dns_host.nil? || self.dns_host.ip.nil? ? self.ip : self.dns_host.ip,
      'dns' => self.dns_host.nil? || self.dns_host.name.nil? ? self.ip : self.dns_host.name,
      'status' => phase,
      'live' => self.live,
      'ready' => self.ready,
      'restarts' => self.restart_count,
      'image' => self.image,
      'last_exit_code' => self.last_exit_code,
      'last_probe_error' => self.last_probe_error,
      'creation_error' => creation_error,
      'next_restart_at' => (restarting? ? self.next_restart_at&.utc&.iso8601 : nil),
      'created_at' => self.created_at&.utc&.iso8601,
      'started_at' => self.started_at&.utc&.iso8601
    }
  end
end

