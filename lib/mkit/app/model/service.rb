require 'mkit/app/model/volume'
require 'mkit/app/model/ingress'
require 'mkit/app/model/resource'
require 'mkit/hpa/autoscale'
require 'mkit/quantity'
require 'etc'
require 'time'
require 'mkit/app/model/probe'
require 'mkit/app/model/service_port'
require 'mkit/app/model/service_config'
require 'mkit/app/model/pod'
require 'mkit/app/model/workflow_run'
require 'mkit/app/helpers/erb_helper'
require 'mkit/container/registry'
require 'mkit/mkit_interface'
require 'mkit/status'
require 'mkit/termination'
require 'mkit/tags'
require 'mkit/vault/resolver'
require 'mkit/utils'
require 'mkit/ctypes'
require 'mkit/app/model/pool'
require 'mkit/app/model/dns_host'
require 'mkit/app/helpers/haproxy'

#
class Service < ActiveRecord::Base
  has_many   :pod, dependent: :destroy
  has_many   :volume, dependent: :destroy
  has_many   :service_config, dependent: :destroy
  has_many   :service_port, dependent: :destroy
  has_many   :probes, dependent: :destroy

  has_one  :lease, dependent: :destroy
  has_one  :dns_host, dependent: :destroy
  has_one  :ingress, dependent: :destroy
  has_one  :resource, dependent: :destroy

  RUNNING = 'running'
  # the phases of a pod that is on its way up
  STARTING_PHASES = [MKIt::Status::CREATING, MKIt::Status::STARTING].freeze
  STOPPED = 'stopped'

  before_destroy :clean_up

  serialize :tags, coder: JSON
  serialize :restart_reasons, coder: JSON
  # the tags a definition left out (an update without `tags` removes them): the answer of an update says so
  attr_reader :removed_tags

  validates :name, uniqueness: true
  validates :name, presence: true

  include MKIt::ERBHelper

  # One creation at a time: the address it reserves (Pool.reserving) and the name it takes are only seen by the
  # others when the transaction commits, so two services created together could get the same address or name.
  # what a definition may say; a key that is not here is a typo (it would be ignored, and the service would not be what was written)
  KEYS = (%w[name image command network ingress resources autoscale probes volumes environment tags] + MKIt::Termination::KEYS).freeze

  def self.validate_keys(config)
    unknown = config.keys.map(&:to_s) - KEYS
    raise_bad_configuration "service has an unknown key '#{unknown.first}' (#{KEYS.join(', ')})" if unknown.any?
  end

  def self.create(yaml)
    config = yaml["service"]
    validate_keys(config)
    MKIt::Vault::Resolver.validate(config['environment']) # before anything is reserved or saved
    Pool.reserving do
      raise MKIt::ServiceAlreadyExists.new unless Service.find_by_name(config['name']).nil?

      create_in_transaction(config)
    end
  end

  def self.create_in_transaction(config)
    ActiveRecord::Base.transaction do
      srv = Service.new(
        name: config['name'],
        version: 1,
        image: config['image'],
        command: config['command'],
        status: MKIt::Status::CREATING
      )

      # reserve pool ip
      srv.lease = Pool.find_by_name(MKIt::Utils.me).reserve_for(srv)

      srv.dns_host = DnsHost.new(
        service: srv,
        name: srv.name,
        ip: srv.lease.ip
      )

      # create service network
      srv.deploy_network

      # configure
      srv.configure(config)
      #
      srv.status = MKIt::Status::CREATED
      srv.save!
      data = { service_id: srv.id, version: srv.version }
      # create pods
      srv.spawn_pods(srv.resource.min_replicas)
      srv
    end
  end

  def configure(config)
    self.configure_termination(config) # first: a bad value must not leave the service half configured
    self.configure_tags(config)
    autoscale = self.parse_autoscale(config)
    self.image = config['image'] if config['image'] != self.image
    self.command = config['command'] if config['command'] != self.command

    self.resource = Resource.create(config['resources'])
    self.configure_autoscale(autoscale)
    self.configure_probes(config)

    # docker network
    self.pods_network = network_from(config)
    self.create_pods_network

    # haproxy config
    self.ingress = Ingress.create(config['ingress'])

    # volumes
    self.volume = []
    config['volumes']&.each { |volume|
      self.add_volume(volume)
    }
    # environment
    self.service_config=[]
    config['environment']&.each_pair { |key,value|
      self.add_service_config(key, value)
    }
    self.volume.each { | volume |
      volume.deploy
    }
  end

  # The `autoscale` block of the definition (optional) as an MKIt::HPA::Autoscale; it is a share of the CPU the pods
  # request, so it is read with that.
  def parse_autoscale(config)
    MKIt::HPA::Autoscale.parse(config['autoscale'], requests_cpu: config.dig('resources', 'requests', 'cpu'))
  end

  # Keeps the block, after the resources (the bounds are theirs). Defining it is asking for it: the autoscaler goes on with
  # the block (when there is room to scale, min_replicas below max_replicas) and off without it, on a create and on an update
  # alike; `mkit hpa` and `mkit scale` change it afterwards. Its desired replicas stay, inside the new bounds, only while
  # it is on; otherwise the service is back to its min_replicas.
  def configure_autoscale(autoscale)
    self.autoscale_target = autoscale&.target
    self.autoscale_scale_up_window = autoscale&.scale_up_window
    self.autoscale_scale_down_window = autoscale&.scale_down_window
    self.hpa_enabled = !autoscale.nil? && self.resource.min_replicas < self.resource.max_replicas
    keep = self.hpa_enabled && self.desired_replicas
    self.desired_replicas = keep ? self.desired_replicas.clamp(self.resource.min_replicas, self.resource.max_replicas) : nil
    self.save if self.persisted?
  end

  def autoscale
    return nil if self.autoscale_target.nil?

    MKIt::HPA::Autoscale.new(self.autoscale_target, self.autoscale_scale_up_window, self.autoscale_scale_down_window)
  end

  def autoscaled?
    !self.autoscale_target.nil?
  end

  # drain_seconds / termination_grace_seconds (optional: without them the configured values apply)
  def configure_termination(config)
    MKIt::Termination.validate(config)
    MKIt::Termination::KEYS.each { |key| self[key] = config[key] }
  end

  # A pod of the service restarted for this reason (Pod::EXIT_REASONS): the counts are kept, so they outlive the pods
  # that a rollout replaces.
  def count_restart(reason)
    with_lock do
      counts = self.restart_reasons.dup
      counts[reason] = counts.fetch(reason, 0) + 1
      update_column(:restart_reasons, counts)
    end
  end

  # `tags` of the definition: it is the whole list, so a definition without them removes the ones the service had
  def configure_tags(config)
    wanted = MKIt::Tags.parse(config['tags'])
    @removed_tags = self.tags - wanted
    self.tags = wanted
  end

  # Adds and/or removes tags (what `mkit tag` / `mkit untag` ask for), with no new version: nothing in the pods changes.
  # The whole list is checked before it is saved. Returns the tags of the service.
  def retag!(add: [], remove: [])
    added = MKIt::Tags.parse(add)
    gone = MKIt::Tags.parse(remove)
    self.tags = MKIt::Tags.parse((self.tags - gone) + added)
    save!
    self.tags
  end

  # the services that have every one of the tags (a list, or a text "a,b"); all of them when there are none
  def self.tagged(tags)
    wanted = MKIt::Tags.parse(tags)
    all.to_a.select { |srv| (wanted - srv.tags).empty? }
  end

  # MKIt::Termination::Policy of the service: its own values, else the ones of mkit_config.yml
  def termination(settings = MKIt::Termination.settings)
    MKIt::Termination.policy(self, settings)
  end

  # liveness / readiness probes (optional)
  def configure_probes(config)
    self.probes = Probe.build_all(config['probes'])
  end

  def probe(kind)
    self.probes.find { |p| p.kind == kind.to_s }
  end

  def update!(yaml)
    Service.validate_keys(yaml['service'])
    MKIt::Vault::Resolver.validate(yaml['service']['environment']) # before anything is saved
    ActiveRecord::Base.transaction do
      config = yaml["service"]
      raise MKIt::ServiceNameMismatch.new unless config['name'] == self.name
      self.version+=1
      self.configure(config)

      self.save
    end
    # after the commit: the jobs read what the transaction wrote
    self.rollout_next
  end

  # Replaces every pod with a new one, as an update does, but the definition stays as it is: for what only counts when
  # a container is created (the variables of every pod in mkit_config.yml). The service gets a new version, so its
  # pods are older; what the definition keeps by version follows the service.
  def rollout!
    ActiveRecord::Base.transaction do
      self.version += 1
      service_config.update_all(version: version)
      service_port.update_all(version: version)
      save!
    end
    # after the commit, as in update!
    rollout_next
  end

  # What `mkit scale` asked for ({ replicas:, min_replicas:, max_replicas: }, what was given), checked against the bounds
  # as they will be: 1 <= min <= max, and the replicas inside them. Raises InvalidConfigurationException.
  def check_scale(request)
    min = request[:min_replicas] || self.resource.min_replicas
    max = request[:max_replicas] || self.resource.max_replicas
    raise_bad_configuration "min_replicas (#{min}) must be less or equal than max_replicas (#{max})" if min > max

    replicas = request[:replicas]
    return if replicas.nil? || replicas.between?(min, max)

    raise_bad_configuration "replicas (#{replicas}) must be between min_replicas (#{min}) and max_replicas (#{max})"
  end

  # A new number of pods and/or new bounds, with no new version: only the numbers are saved, the supervisor finds the
  # replicas off and the pods missing are created and the ones in excess retired, one at a time (a service that is stopped
  # has them settled when it starts). A number of pods is the operator taking over: the autoscaler goes off. The desired
  # replicas stay inside the bounds.
  def scale!(replicas: nil, min_replicas: nil, max_replicas: nil, source: nil)
    return autoscale_to!(replicas) if source.to_s == 'hpa'

    check_scale(replicas: replicas, min_replicas: min_replicas, max_replicas: max_replicas)
    transaction do
      self.resource.bounds!(min_replicas || self.resource.min_replicas, max_replicas || self.resource.max_replicas)
      if replicas
        update_columns(desired_replicas: replicas, hpa_enabled: false)
      elsif desired_replicas
        update_column(:desired_replicas, desired_replicas.clamp(self.resource.min_replicas, self.resource.max_replicas))
      end
    end
  end

  # Turns the autoscaler on: the service must have the block and room to scale. The replicas it has are held to the bounds.
  def enable_hpa!
    raise_bad_configuration "service #{self.name} has no autoscale block" unless self.autoscaled?
    raise_bad_configuration "min_replicas and max_replicas are the same (#{self.resource.min_replicas}): there is nothing to scale" \
      if self.resource.min_replicas == self.resource.max_replicas

    update_columns(hpa_enabled: true, desired_replicas: self.replicas.clamp(self.resource.min_replicas, self.resource.max_replicas))
  end

  # Turns it off; the service keeps the pods it has (the desired replicas stay).
  def disable_hpa!
    update_column(:hpa_enabled, false)
  end

  # What `mkit hpa status` says: utilization is what the Collector has (a ratio of the CPU requested, nil: no reading).
  def hpa_status(utilization:, cpus: Etc.nprocessors)
    {
      'configured' => self.autoscaled?, 'enabled' => self.hpa_enabled, 'current' => self.active_pods.size,
      'desired' => self.replicas, 'min' => self.resource.min_replicas, 'max' => self.resource.max_replicas,
      'target' => self.autoscale&.target, 'utilization' => utilization && (utilization * 100).round(1),
      'last_scaled_at' => self.last_scaled_at&.utc&.iso8601, 'warnings' => hpa_warnings(cpus)
    }
  end

  # the most pods asking for more CPU than the host has: a warning, not a refusal (a request is not a reservation)
  def hpa_warnings(cpus)
    millicores = MKIt::Quantity.millicores(self.resource.cpu_requests)
    return [] unless self.autoscaled? && millicores&.positive?

    cores = self.resource.max_replicas * millicores / 1000.0
    return [] if cores <= cpus

    ["max_replicas (#{self.resource.max_replicas}) x requests.cpu (#{self.resource.cpu_requests}) is #{cores} cores, the host has #{cpus}"]
  end

  # What the autoscaler asks for: the desired replicas, held to the bounds, and when. Nothing when the autoscaler was
  # turned off since it decided (the operator took over).
  def autoscale_to!(replicas)
    return unless self.hpa_enabled

    update_columns(desired_replicas: replicas.clamp(self.resource.min_replicas, self.resource.max_replicas),
                   last_scaled_at: Time.now)
  end

  # The pods are what the service wants: it runs, none is of an older version, none is missing or in excess. What the
  # autoscaler waits for before it counts them.
  def settled?
    wanted_running? && !replicas_off? && self.pod.reload.none? { |p| p.version.to_i < self.version.to_i }
  end

  # Rolling replacement, one pod at a time (one more than wanted at most, never one less): each pod of an
  # older version is replaced by a new one that must be ready before the old one goes away. Called after
  # the update, after each replacement and when the service starts. Without older pods it only completes the
  # replicas.
  #  - a stopped service is not touched: the pods that stay on an old version are replaced when it starts
  #  - while a replacement is in progress nothing else starts; the one that ends asks again, so an update in
  #    the middle of a rollout only changes what the next replacements are
  def rollout_next
    return unless self.wanted_running?

    stale = self.pod.reload.select { |p| p.version.to_i < self.version.to_i }
    return self.settle_replicas if stale.empty?
    return if self.replacing?(stale)

    if self.active_pods.size - stale.size >= self.replicas
      stale.each(&:destroy) # nothing to replace: the service shrank
    else
      self.replace_pod(stale.first)
    end
  end

  # Without older pods: completes the replicas, or retires the one that is in excess (one at a time, the next one
  # is asked for when the retirement ends).
  def settle_replicas
    return self.spawn_pods(self.missing_pods) if self.missing_pods.positive?
    return unless self.excess_pods.positive?
    return if self.retiring? || MkitJob.pending?(:retire_pod_saga, self.id)

    self.retire_pod(self.retire_choice)
  end

  # Takes the pod out of service with the drain (no pod takes its place).
  def retire_pod(pod)
    MkitJob.publish(topic: :retire_pod_saga, service_id: self.id, data: { old_pod_id: pod.id })
  end

  # the pod that goes first: one that does not serve, else the newest
  def retire_choice
    self.active_pods.min_by { |p| [p.ready? ? 1 : 0, -p.id] }
  end

  def retiring?
    WorkflowRun.where(name: 'retire_pod', service_id: self.id, status: WorkflowRun::OPEN).exists?
  end

  # The pods that count as replicas: not the ones that are leaving, replaced by another pod or retired.
  def active_pods
    leaving = WorkflowRun.leaving_pod_ids(self.id) + MkitJob.leaving_pod_ids(self.id)
    self.pod.reload.reject { |p| leaving.include?(p.id) }
  end

  # true while a workflow is replacing one of these (old) pods
  def replacing?(stale_pods)
    ids = stale_pods.map(&:id)
    WorkflowRun.where(name: 'replace_pod', service_id: self.id, status: WorkflowRun::OPEN)
               .any? { |run| ids.include?(run.context['old_pod_id']) }
  end

  # what the service should be doing (running | stopped); written before acting
  def want(state)
    update_column(:desired_state, state) if persisted? && desired_state != state
  end

  def wanted_running?
    desired_state == RUNNING
  end

  # Removes a pod of the service. Graceful (and the service runs): a new pod comes first and the old one is taken out
  # with the drain, so no request is lost. Otherwise it is killed now, and the supervisor completes the replicas.
  def remove_pod(pod, graceful: true)
    return pod.kill! unless graceful && wanted_running?

    replace_pod(pod)
  end

  # Creates the new pod and starts the workflow that swaps it for the old one.
  def replace_pod(old_pod)
    new_pod = self.build_pod
    MkitJob.publish(topic: :replace_pod_saga, service_id: self.id,
                    data: { pod_name: new_pod.name, old_pod_id: old_pod.id })
  end

  # the network the configuration asks for; the one of this MKIt (`mkit.name`) when it does not
  def network_from(config)
    config['network'].nil? || config['network'].empty? ? MKIt::Utils.me : config['network']
  end

  def create_pods_network
    networks = MKIt::Container::Registry.api.networks
    networks.create(self.pods_network) unless networks.exists?(self.pods_network)
  end

  def deploy_network
    # create service interface...
    self.lease.confirm
    self.lease.up
  end

  def add_volume(volume_config)
    v = Volume.create(self, volume_config)
    self.volume << v
    v
  end

  def add_service_config(key, value)
    v = ServiceConfig.create(service: self, key: key, value: value)
    self.service_config << v
    v
  end

  def current_configs
    self.service_config&.select{ |x| x.ctype == MKIt::CType::ENVIRONMENT.to_s && x.version == self.version}
  end

  def current_ports
    self.service_port&.select{ |x| x.version == self.version}
  end

  def my_dns
    MKIt::Interface.ip
  end

  # What the service is doing, from the phases of its pods (the column is only the last value that was kept: the
  # pods change without a container event, e.g. a container that could not be created, so it is not read).
  #  - stopped on purpose: STOPPED
  #  - no pod runs: CREATING (nothing has started yet), FAILED (one could not be created), RESTARTING (all are coming
  #    back) or STOPPED
  #  - some run: RUNNING when the others are only starting (a start, a rollout), DEGRATED when one failed, is coming
  #    back or stopped (the spelling is the one the API has always had)
  def status
    return MKIt::Status::STOPPED unless wanted_running?

    phases = self.pod.reload.map(&:phase)
    return MKIt::Status::CREATING if phases.empty?

    running = phases.count(MKIt::Status::RUNNING)
    return MKIt::Status::RUNNING if running == phases.size
    return running_status(phases - [MKIt::Status::RUNNING]) if running.positive?

    idle_status(phases)
  end

  # Keeps what status says (and the status of each pod, from its container).
  def update_status!
    self.pod.each(&:set_status_from_container)
    update_column(:status, status)
    status
  end

  #
  # ha proxy configs & template
  #
  # pods that can receive traffic: the ready ones (live and with an ip). The ip is checked again so
  # that a stale ready flag can never render a server line without an address.
  def proxy_pods
    self.pod.select { |p| p.ready? && !p.ip.to_s.empty? }
  end

  # a proxy config only makes sense when there is a ready pod to route to
  def routable?
    proxy_pods.any?
  end

  def proxy_filename
    my_addr = self.lease.ip.split('.')[3]
    "#{'%04i' % my_addr.to_i}_#{self.name}.cfg"
  end

  def proxy_config
    # config
    haproxy = parse
    filename = proxy_filename
    MKItLogger.debug("haproxy config file: #{filename}")
    {filename: filename, data: haproxy}
  end

  def parse
    parse_model(MKIt::Templates::HAPROXY).result(binding)
  end

  def clean_up
    MkitJob.publish(topic: :cancel_rollout, service_id: self.id)
    MkitJob.publish(topic: :destroy_proxy_config, service_id: self.id, data: {filename: proxy_filename})
  end

  # By name first: the name of a pod is made of hex digits, and the database would read "42f0ab12cd34" as the id 42.
  # By id only when what was asked is a number.
  def find_pod_by_id_or_name(pod_id)
    pod = self.pod.find_by(name: pod_id.to_s)
    pod ||= self.pod.find_by(id: pod_id.to_i) if pod_id.to_s.match?(/\A\d+\z/)
    pod
  end
  #
  # ctrl
  #
  # Starts the service, repairing it first: the pods missing to reach min_replicas are created and so is
  # the network (both can be gone, e.g. after a `docker rm` / `docker network rm`). The pods that already
  # exist are started; one without container is recreated by Pod#start.
  def start
    want(RUNNING)
    existing = self.pod.to_a
    self.create_pods_network
    self.spawn_pods(missing_pods)
    existing.each { |p|
      MkitJob.publish(topic: :start_pod, service_id: self.id, pod_id: p.id)
    }
    # the pods that stayed on an old version while it was stopped
    self.rollout_next
  end

  def min_replicas
    self.resource&.min_replicas || 1
  end

  def max_replicas
    self.resource&.max_replicas || min_replicas
  end

  # The pods the service keeps: what was asked for (`mkit scale`, or the autoscaler), else its min_replicas.
  def replicas
    self.desired_replicas || self.min_replicas
  end

  # Pods are missing or in excess and none is of an older version (the rollout has its own steps for those): the
  # supervisor asks for the replicas to be settled. A hint only: Service#rollout_next, run in the line of the jobs of
  # the service, decides again.
  def replicas_off?
    return false unless wanted_running?

    pods = self.pod.reload
    pods.none? { |p| p.version.to_i < self.version.to_i } && (missing_pods.positive? || excess_pods.positive?)
  end

  # pods needed to reach the replicas
  def missing_pods
    [replicas - self.active_pods.size, 0].max
  end

  # pods in excess of the replicas (the service was scaled down)
  def excess_pods
    [self.active_pods.size - replicas, 0].max
  end

  # Creates `count` pods and publishes the saga that creates (and starts) their containers.
  def spawn_pods(count)
    count.times do
      pd = self.build_pod
      MkitJob.publish(topic: :create_pod_saga, service_id: self.id, data: { pod_name: pd.name })
    end
  end

  # a pod of the current version (its container is created by a workflow)
  # some pods run: the others are starting (still fine) or not (DEGRATED)
  def running_status(others)
    (others - STARTING_PHASES).empty? ? MKIt::Status::RUNNING : MKIt::Status::DEGRATED
  end

  # no pod runs
  def idle_status(phases)
    return MKIt::Status::FAILED if phases.include?(MKIt::Status::FAILED)
    return MKIt::Status::RESTARTING if phases.all?(MKIt::Status::RESTARTING)
    return MKIt::Status::CREATING if (phases - STARTING_PHASES).empty?

    MKIt::Status::STOPPED
  end

  def build_pod
    pd = Pod.new(status: MKIt::Status::CREATED, image: self.image, version: self.version,
                 name: SecureRandom.uuid.gsub('-', '')[0..11])
    self.pod << pd
    pd
  end

  def stop
    want(STOPPED)
    # the replacements in progress give up: they must not bring a pod up on a stopped service
    MkitJob.publish(topic: :cancel_rollout, service_id: self.id)
    self.pod.each { |p|
      MkitJob.publish(topic: :stop_pod, service_id: self.id, pod_id: p.id)
    }
  end

  def log
    out = ""
    self.pod.each { |p|
      out << "<<<< %s | %s >>>>\n" % [self.name, p.name]
      out << MKIt::Container::Registry.api.containers.logs(p.name)
    }
    out
  end
  def to_h(options = {})
    details = options[:details] || false

    yaml = {}
    yaml['service'] = {}
    srv = yaml['service']
    srv['name'] = self.name
    srv['image'] = self.image
    srv['command'] = self.command
    srv['network'] = self.pods_network
    srv['tags'] = self.tags unless self.tags.empty?
    MKIt::Termination::KEYS.each { |key| srv[key] = self[key] unless self[key].nil? }
    if details
      srv['status'] = self.status
      srv['version'] = self.version
      srv['ip'] = self.lease.ip
      srv['dns'] = self.dns_host.name
      srv['pods'] = []
      self.pod.each { |p|
        srv['pods'] << p.to_h
      }
    end

    srv['ingress'] = self.ingress.to_h(options)
    srv['resources'] = self.resource.to_h
    srv['autoscale'] = autoscale_to_h if self.autoscaled?
    srv['probes'] = self.probes.to_h { |p| [p.kind, p.to_h] } unless self.probes.empty?

    srv['volumes'] = []
    self.volume.each { |v| srv['volumes'] << v.uri }
    srv['environment'] = {}
    self.service_config.each { |c|
      srv['environment'][c.key] = "#{c.value}"
    }
    yaml
  end

  def autoscale_to_h
    { 'target' => autoscale.target, 'scale_up' => { 'window' => autoscale.scale_up_window },
      'scale_down' => { 'window' => autoscale.scale_down_window } }
  end

  def as_json(options = {})
    srv = super
    a=[:pod, :volume, :service_config, :ingress]
    a.each { | k | 
      srv[k] ||= []
      self.send(k).each { |v| 
        srv[k] << v.as_json
      }
    }
    srv
  end
end
