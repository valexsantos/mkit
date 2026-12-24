# frozen_string_literal: true

require 'json'
require 'rack/utils'
require 'mkit/app/mkit_server'
require 'mkit/container/registry'
require 'mkit/container/errors'
require 'mkit/host'
require 'mkit/health'
require 'mkit/readiness'
require 'mkit/ttl_cache'
require 'mkit/app/helpers/api_helpers'
require 'mkit/app/helpers/scale_helper'
require 'mkit/app/helpers/hpa_helper'
require 'mkit/app/helpers/api_presenters'
require 'mkit/app/helpers/used_by'
require 'mkit/app/helpers/prune'
require 'mkit/app/helpers/overview'
require 'mkit/app/helpers/database_status'
require 'mkit/app/helpers/metrics'
require 'mkit/dns_stats'

# The JSON API (see docs/api.md). It sits behind the same X-API-KEY filter as the rest of the server; only its own
# paths (/api/v1/...) answer errors as JSON, the text endpoints of the other controllers keep their format.
class ApiController < MKIt::Server
  PREFIX = MKIt::ApiHelpers::PREFIX

  # when the daemon loaded the api: the start of the daemon for what the overview calls its uptime
  set :started_at, Time.now
  # what the container runtime says of itself and what it stores is worked out by the runtime when asked, and can take
  # seconds: kept for a while
  set :runtime_cache, MKIt::TtlCache.new(ttl: 30)

  helpers MKIt::ApiHelpers
  helpers MKIt::ScaleHelper
  helpers MKIt::HpaHelper

  error MKIt::BaseException do |e|
    api_request? ? api_error(e.error_code, e.message) : halt(e.error_code, e.message)
  end

  error do |e|
    MKItLogger.debug e
    message = "Internal server error: #{e.message}"
    api_request? ? api_error(500, message) : halt(500, message)
  end

  # what was halted with a status (a 401 of the filter, a 404 of a service): its message in the error format
  error 400..599 do
    next unless api_request? && !request.env['mkit.api.rendered']

    text = Array(response.body).join.strip
    text = Rack::Utils::HTTP_STATUS_CODES[response.status].to_s if text.empty? || text.start_with?('<')
    api_error(response.status, text)
  end

  get "#{PREFIX}/overview" do
    overview = MKIt::Overview.new(
      services: services, system: runtime.system, containers: runtime.containers, images: runtime.images,
      host: MKIt::Host.new, health: MKIt::Health.of(MKIt::System),
      database: MKIt::DatabaseStatus.current,
      cache: settings.runtime_cache, started_at: settings.started_at, runtime: MKIt::Container::Registry.runtime,
      readiness: readiness, now: -> { now }
    )
    json(overview.to_h)
  end

  # what Prometheus scrapes (see docs/metrics.md): it reads only what is cheap, the daemon keeps no history of it
  get '/metrics' do
    content_type MKIt::Metrics::CONTENT_TYPE
    srvs = services
    collector = MKIt::System[:collector]
    MKIt::Metrics.new(
      services: srvs.map { |srv| MKIt::ApiPresenters.service(srv, now: now) }, host: MKIt::Host.new.snapshot,
      health: MKIt::Health.of(MKIt::System).to_h, database: MKIt::DatabaseStatus.current.to_h,
      runtime: runtime_info, uptime: (now - settings.started_at).to_i,
      readings: collector.readings, age: collector.age,
      utilization: srvs.to_h { |srv| [srv.name, collector.utilization(srv.name)] }, replicas: replicas_of(srvs),
      hpa: hpa_of(srvs), autoscaler: MKIt::System[:autoscaler].observations, targets: hpa_targets_of(srvs),
      dns: MKIt::System[:dns_stats].snapshot
    ).to_s
  end

  # ?tag=a,b: only the services that have every one of the tags
  get "#{PREFIX}/services" do
    json((params[:tag] ? Service.tagged(params[:tag]) : services).map { |srv| present(srv) })
  end

  get "#{PREFIX}/services/:id" do
    json(present(find_service))
  end

  # the definition as `mkit create` takes it (details=true adds what mkit knows of it: status, ip, version, pods)
  get "#{PREFIX}/services/:id/config" do
    details = params[:details].to_s == 'true'
    json('config' => find_service.to_h({ details: details }).to_yaml(line_width: -1))
  end

  # the body is the YAML of `mkit create`
  post "#{PREFIX}/services" do
    json(present(Service.create(service_yaml)), 201)
  end

  # a rolling update: the pods are replaced one at a time, so the service is as it was when the request came
  put "#{PREFIX}/services/:id" do
    srv = find_service
    srv.update!(service_yaml)
    json(present(srv).merge('tags_removed' => srv.removed_tags.to_a), 202)
  end

  # { "add": ["a"], "remove": ["b"] }, any of them (a list, or a text "a,b"): no new version, the pods do not change
  put "#{PREFIX}/services/:id/tags" do
    srv = find_service
    srv.retag!(**tags_body)
    json(present(srv))
  end

  # asynchronous too: the pods and the proxy config go in the job
  delete "#{PREFIX}/services/:id" do
    srv = find_service
    MkitJob.publish(topic: :delete_service, service_id: srv.id)
    json(present(srv), 202)
  end

  # the jobs are asynchronous: 202, the service is as it was when the request came
  put "#{PREFIX}/services/:id/start" do
    srv = find_service
    MkitJob.publish(topic: :start_service, service_id: srv.id)
    json(present(srv), 202)
  end

  put "#{PREFIX}/services/:id/stop" do
    srv = find_service
    MkitJob.publish(topic: :stop_service, service_id: srv.id)
    json(present(srv), 202)
  end

  put "#{PREFIX}/services/:id/restart" do
    srv = find_service
    MkitJob.publish(topic: :stop_service, service_id: srv.id)
    MkitJob.publish(topic: :start_service, service_id: srv.id)
    json(present(srv), 202)
  end

  # a new number of pods and/or new bounds, with no new version: the missing pods are created, the ones in excess retired
  # (with the drain). Body: { "replicas": 3, "min_replicas": 2, "max_replicas": 5 }, any of them.
  put "#{PREFIX}/services/:id/scale" do
    srv = find_service
    publish_scale(srv, scale_body)
    json(present(srv), 202)
  end

  # what the autoscaler of the service sees and wants (see `mkit hpa status`)
  get "#{PREFIX}/services/:id/hpa" do
    json(hpa_status_of(find_service))
  end

  # { "enabled": true } turns the autoscaler on (400 when the service has no autoscale block, or nothing to scale), false off
  put "#{PREFIX}/services/:id/hpa" do
    srv = find_service
    enabled = hpa_enabled_of_body
    enabled ? srv.enable_hpa! : srv.disable_hpa!
    json(hpa_status_of(srv))
  end

  # replaces the pods by new ones, one at a time and without a cut (what is read when a container is created)
  put "#{PREFIX}/services/:id/rollout" do
    srv = find_service
    MkitJob.publish(topic: :rollout_service, service_id: srv.id)
    json(present(srv), 202)
  end

  # Removes a pod. By default a new pod takes its place first and the old one leaves with the drain (no request is
  # lost); graceful=false kills it now, with no time to exit, and the supervisor completes the replicas.
  delete "#{PREFIX}/services/:id/pods/:pod_id" do
    srv = find_service
    pod = srv.find_pod_by_id_or_name(params[:pod_id])
    halt 404, "Couldn't find Pod '#{params[:pod_id]}'" unless pod

    srv.remove_pod(pod, graceful: params[:graceful] != 'false')
    json(present(srv.reload), 202)
  end

  get "#{PREFIX}/containers" do
    used = MKIt::UsedBy.new(services)
    list = from_runtime { runtime.containers.list }.sort_by { |c| c.name.downcase }
    json(list.map { |c| MKIt::ApiPresenters.container(c, used.container(c.name)) })
  end

  # Any container of the runtime, a pod of mkit or not. mkit finds its containers by name (unique, and known before the
  # container exists), and so does this. A pod whose container is stopped or removed is a crash to the supervisor, which
  # starts it again.
  %w[start stop].each do |action|
    post "#{PREFIX}/containers/:name/#{action}" do
      from_runtime { runtime.containers.public_send(action, existing_container(params[:name])) }
      halt 204
    end
  end

  # what the runtime says of a container, an image, a volume or a network, as it says it: the details of the dashboard
  get "#{PREFIX}/containers/:name/inspect" do
    json(from_runtime { runtime.containers.inspect_raw(existing_container(params[:name])) })
  end

  get "#{PREFIX}/images/:id/inspect" do
    # by an id the runtime lists, as when one is removed (a reference that is not one is not asked: Podman answers 500 to it)
    json(inspected('Image', params[:id], /./) { |id| runtime.images.list.any? { |i| i.id == id } ? runtime.images.find(id) : nil })
  end

  get "#{PREFIX}/volumes/:name/inspect" do
    json(inspected('Volume', params[:name], RUNTIME_NAME) { |name| runtime.volumes.find(name) })
  end

  get "#{PREFIX}/networks/:name/inspect" do
    json(inspected('Network', params[:name], RUNTIME_NAME) { |name| runtime.networks.find(name) })
  end

  delete "#{PREFIX}/containers/:name" do
    from_runtime { runtime.containers.remove(existing_container(params[:name])) }
    halt 204
  end

  get "#{PREFIX}/networks" do
    used = MKIt::UsedBy.new(services)
    # the ones the runtime makes first, then the others; each by name
    list = from_runtime { runtime.networks.list }.sort_by do |n|
      [MKIt::Container::Networks::PREDEFINED.include?(n.name) ? 0 : 1, n.name.downcase]
    end
    json(list.map { |n| MKIt::ApiPresenters.network(n, used.network(n.name)) })
  end

  # the containers attached are only known when the network is asked for alone
  get "#{PREFIX}/networks/:name" do
    network = existing_network(params[:name])
    used = MKIt::UsedBy.new(services)
    pods = network.containers.to_h { |c| [c['name'], used.container(c['name'])] }
    json(MKIt::ApiPresenters.network(network, used.network(network.name), with_containers: true, container_owners: pods))
  end

  # the runtime refuses a network that has containers (409), and the ones it makes itself
  delete "#{PREFIX}/networks/:name" do
    from_runtime { runtime.networks.remove(existing_network(params[:name]).name) }
    halt 204
  end

  post "#{PREFIX}/networks/prune" do
    json(MKIt::ApiPresenters.prune(from_runtime { prune.networks(dry_run: dry_run?) }))
  end

  get "#{PREFIX}/images" do
    used = MKIt::UsedBy.new(services)
    list = from_runtime { runtime.images.list }
    json(list.map { |i| MKIt::ApiPresenters.image(i, used.image(i.tags)) })
  end

  get "#{PREFIX}/volumes" do
    used = MKIt::UsedBy.new(services)
    list = from_runtime { runtime.volumes.list }
    json(list.map { |v| MKIt::ApiPresenters.volume(v, used.volume(v.name)) })
  end

  # what no container and no service of mkit needs; dry_run=true only says what would go
  post "#{PREFIX}/containers/prune" do
    json(MKIt::ApiPresenters.prune(from_runtime { prune.containers(dry_run: dry_run?) }))
  end

  post "#{PREFIX}/images/prune" do
    json(MKIt::ApiPresenters.prune(from_runtime { prune.images(dry_run: dry_run?) }))
  end

  post "#{PREFIX}/volumes/prune" do
    json(MKIt::ApiPresenters.prune(from_runtime { prune.volumes(dry_run: dry_run?) }))
  end

  # by image id: every tag goes. A service that is stopped may need it (it is pulled again when it starts), the page
  # asks before; a container that uses it makes the runtime answer 409.
  delete "#{PREFIX}/images/:id" do
    from_runtime do
      image = runtime.images.list.find { |i| i.id == params[:id] }
      halt 404, "Couldn't find Image '#{params[:id]}'" unless image
      prune.remove_image(image)
    end
    halt 204
  end

  # the data of a volume cannot be pulled again: the volume of a service is not removed, even a stopped one
  delete "#{PREFIX}/volumes/:name" do
    from_runtime do
      known = runtime.volumes.list.any? { |v| v.name == params[:name] }
      halt 404, "Couldn't find Volume '#{params[:name]}'" unless known
      owners = MKIt::UsedBy.new(services).volume(params[:name])
      halt 409, "Volume '#{params[:name]}' is used by #{service_names(owners)}" unless owners.empty?
      runtime.volumes.remove(params[:name])
    end
    halt 204
  end

  get "#{PREFIX}/host" do
    json(MKIt::Host.new.snapshot)
  end

  # 200 when every loop of the daemon is ticking, 503 when one is stuck (the same as GET /mkit/health)
  get "#{PREFIX}/health" do
    health = MKIt::Health.of(MKIt::System)
    json(health.to_h, health.healthy? ? 200 : 503)
  end

  # 200 when the daemon can do its work, 503 when something it needs is missing (the container runtime): it is alive
  # then (health), it answers, and what needs the runtime waits
  get "#{PREFIX}/ready" do
    json(readiness.to_h, readiness.ready? ? 200 : 503)
  end

  # an api path that is not one of the above
  %i[get put post delete].each do |verb|
    send(verb, "#{PREFIX}/*") { halt 404, "No such endpoint: #{request.request_method} #{request.path_info}" }
  end
end
