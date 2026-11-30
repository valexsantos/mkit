require 'mkit/container/registry'
require 'mkit/container/spec'
require 'mkit/app/model/service'
require 'mkit/status'

class Pod < ActiveRecord::Base
  belongs_to :service
  has_one    :dns_host, dependent: :destroy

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

  # Recomputes live / ready from the container info (nil: the container does not exist) and saves them.
  #  - live:  the container runs
  #  - ready: live and has an ip (a stopped pod keeps its last ip but is not ready)
  # Without probes this is the whole state; readiness probes will further restrict ready.
  # Returns true when ready changed, i.e. when the proxy config must be refreshed.
  def sync_state(info)
    was_ready = self.ready
    self.live = info&.running? ? true : false
    self.ready = self.live && !self.ip.to_s.empty?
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

  # The container started: a start after the first one is a restart.
  def mark_started
    self.restart_count += 1 unless self.started_at.nil?
    self.started_at = Time.now
    self.save
  end

  def mark_exited(exit_code)
    self.update(last_exit_code: exit_code)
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
    info = container
    if info.nil?
      MKItLogger.warn("pod #{self.name} has no container, creating it")
      MkitJob.publish(topic: :create_pod_saga, data: { pod_name: self.name })
    elsif !info.running?
      containers.start(self.name)
    end
  end

  def stop
    containers.stop(self.name) if container&.running?
  end

  # MKIt::Container::Info of the pod's container, nil when it does not exist
  def container
    containers.find(self.name)
  end

  def containers
    MKIt::Container::Registry.api.containers
  end

  def clean_up
    # stop and destroy pod
    MkitJob.publish(topic: :destroy_pod_saga,
                    service_id: self.service.id,
                    pod_id: self.id,
                    data: {pod_name: self.name}
    )
  end

  def to_h
    {
      'name' => self.name,
      'ip' => self.dns_host.nil? || self.dns_host.ip.nil? ? self.ip : self.dns_host.ip,
      'dns' => self.dns_host.nil? || self.dns_host.name.nil? ? self.ip : self.dns_host.name,
      'status' => self.status,
      'ready' => self.ready,
      'restarts' => self.restart_count,
      'image' => self.image,
      'last_exit_code' => self.last_exit_code,
      'created_at' => self.created_at&.utc&.iso8601,
      'started_at' => self.started_at&.utc&.iso8601
    }
  end
end

