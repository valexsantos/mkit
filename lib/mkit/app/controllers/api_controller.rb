# frozen_string_literal: true

require 'json'
require 'rack/utils'
require 'mkit/app/mkit_server'
require 'mkit/container/registry'
require 'mkit/container/errors'
require 'mkit/host'
require 'mkit/health'
require 'mkit/ttl_cache'
require 'mkit/app/helpers/api_helpers'
require 'mkit/app/helpers/api_presenters'
require 'mkit/app/helpers/used_by'
require 'mkit/app/helpers/overview'

# The JSON API (see docs/api.md). It sits behind the same X-API-KEY filter as the rest of the server; only its own
# paths (/api/v1/...) answer errors as JSON, the text endpoints of the other controllers keep their format.
class ApiController < MKIt::Server
  PREFIX = MKIt::ApiHelpers::PREFIX

  # when the daemon loaded the api: the start of the daemon for what the overview calls its uptime
  set :started_at, Time.now
  # what the container runtime stores is worked out by the daemon when asked: kept for a while
  set :usage_cache, MKIt::TtlCache.new(ttl: 60)

  helpers MKIt::ApiHelpers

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
      services: services, system: runtime.system, host: MKIt::Host.new, health: MKIt::Health.of(MKIt::System),
      cache: settings.usage_cache, started_at: settings.started_at, now: -> { now }
    )
    json(overview.to_h)
  end

  get "#{PREFIX}/services" do
    json(services.map { |srv| MKIt::ApiPresenters.service(srv, now: now) })
  end

  get "#{PREFIX}/services/:id" do
    json(MKIt::ApiPresenters.service(find_service, now: now))
  end

  # the jobs are asynchronous: 202, the service is as it was when the request came
  put "#{PREFIX}/services/:id/start" do
    srv = find_service
    MkitJob.publish(topic: :start_service, service_id: srv.id)
    json(MKIt::ApiPresenters.service(srv, now: now), 202)
  end

  put "#{PREFIX}/services/:id/stop" do
    srv = find_service
    MkitJob.publish(topic: :stop_service, service_id: srv.id)
    json(MKIt::ApiPresenters.service(srv, now: now), 202)
  end

  put "#{PREFIX}/services/:id/restart" do
    srv = find_service
    MkitJob.publish(topic: :stop_service, service_id: srv.id)
    MkitJob.publish(topic: :start_service, service_id: srv.id)
    json(MKIt::ApiPresenters.service(srv, now: now), 202)
  end

  get "#{PREFIX}/containers" do
    used = MKIt::UsedBy.new(services)
    list = from_runtime { runtime.containers.list }
    json(list.map { |c| MKIt::ApiPresenters.container(c, used.container(c.name)) })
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

  get "#{PREFIX}/host" do
    json(MKIt::Host.new.snapshot)
  end

  # 200 when every loop of the daemon is ticking, 503 when one is stuck (the same as GET /mkit/health)
  get "#{PREFIX}/health" do
    health = MKIt::Health.of(MKIt::System)
    json(health.to_h, health.healthy? ? 200 : 503)
  end

  # an api path that is not one of the above
  %i[get put post delete].each do |verb|
    send(verb, "#{PREFIX}/*") { halt 404, "No such endpoint: #{request.request_method} #{request.path_info}" }
  end
end
