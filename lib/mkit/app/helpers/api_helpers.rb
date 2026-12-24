# frozen_string_literal: true

require 'json'
require 'yaml'
require 'mkit/exceptions'
require 'mkit/readiness'
require 'mkit/app/helpers/api_presenters'
require 'mkit/container/registry'
require 'mkit/container/errors'

module MKIt
  # What the routes of ApiController share: the JSON answers and what they read the data from.
  module ApiHelpers
    PREFIX = '/api/v1'

    # a body the api already formatted (an error handler must not wrap it again)
    def json(data, status = 200)
      request.env['mkit.api.rendered'] = true
      status(status)
      content_type :json
      JSON.generate(data)
    end

    def api_request?
      request.path_info.start_with?("#{PREFIX}/")
    end

    # { "error": { "code": 404, "message": "..." } }
    def api_error(code, message)
      json({ 'error' => { 'code' => code, 'message' => message.to_s } }, code)
    end

    def now
      Time.now
    end

    def runtime
      MKIt::Container::Registry.api
    end

    def services
      Service.all.to_a
    end

    def readiness
      MKIt::Readiness.current
    end

    # a service as the API says it: its state is UNKNOWN while the daemon is not ready (what it has may be stale)
    # a service with an autoscale block also tells what its autoscaler sees (see `mkit hpa status`)
    def present(srv)
      MKIt::ApiPresenters.service(srv, now: now, known: readiness.ready?, hpa: (hpa_status_of(srv) if srv.autoscaled?))
    end

    # { service name => { min:, max:, desired: } }: the pods a service has at least, at most, and keeps (see `mkit scale`)
    def replicas_of(srvs)
      srvs.to_h { |srv| [srv.name, { min: srv.min_replicas, max: srv.resource&.max_replicas, desired: srv.replicas }] }
    end

    # { service name => 1 or 0 } for the services that have an autoscale block: whether its autoscaler is on
    def hpa_of(srvs)
      srvs.select(&:autoscaled?).to_h { |srv| [srv.name, srv.hpa_enabled ? 1 : 0] }
    end

    # { service name => the CPU it aims at, as a ratio of the request (0.7 for 70 %) } for the services that have an autoscale block
    def hpa_targets_of(srvs)
      srvs.select(&:autoscaled?).to_h { |srv| [srv.name, srv.autoscale.target / 100.0] }
    end

    # the YAML of a service in the body of the request (what `mkit create` reads from a file)
    def service_yaml
      yaml = YAML.safe_load(request.body.read.to_s)
      return yaml if yaml.is_a?(Hash) && yaml['service'].is_a?(Hash)

      raise MKIt::InvalidConfigurationException, "the body must be a YAML with a 'service' key"
    rescue Psych::SyntaxError => e
      raise MKIt::InvalidConfigurationException, "invalid YAML: #{e.message}"
    end

    # { replicas:, min_replicas:, max_replicas: } of the body (any of them); a body that is not that has none
    def scale_body
      body = JSON.parse(request.body.read.to_s)
      body = {} unless body.is_a?(Hash)
      { replicas: body['replicas'], min_replicas: body['min_replicas'], max_replicas: body['max_replicas'] }
    rescue JSON::ParserError
      {}
    end

    # { add:, remove: } of the body of a request to tag a service
    def tags_body
      body = JSON.parse(request.body.read.to_s)
      body = {} unless body.is_a?(Hash)
      { add: body['add'], remove: body['remove'] }
    rescue JSON::ParserError
      raise MKIt::InvalidConfigurationException, 'the body must be { "add": [...], "remove": [...] }'
    end

    # true or false of { "enabled": ... }; anything else is a 400
    def hpa_enabled_of_body
      body = JSON.parse(request.body.read.to_s)
      enabled = body.is_a?(Hash) ? body['enabled'] : nil
      return enabled if [true, false].include?(enabled)

      raise MKIt::InvalidConfigurationException, 'enabled must be true or false'
    rescue JSON::ParserError
      raise MKIt::InvalidConfigurationException, 'enabled must be true or false'
    end

    def find_service
      srv = Service.find_by_id(params[:id]) || Service.find_by_name(params[:id])
      halt 404, "Couldn't find Service '#{params[:id]}'" unless srv
      srv
    end

    # the container runtime may be down: that is a 503 of the endpoint that needs it. A 409 of the runtime is a
    # conflict (something is still using what was asked to go), and says so in its own words.
    # what the runtime says of itself, nil when it does not answer (for what must not fail because of it)
    # what the runtime says of itself is worked out by the runtime when asked, and Podman takes a second to say it: a
    # scrape every few seconds must not wait for it (the same cache as the overview)
    def runtime_info
      MKIt::ApiPresenters.system(settings.runtime_cache.fetch(:system_info) { runtime.system.info })
    rescue MKIt::Container::Error
      nil
    end

    def from_runtime
      yield
    rescue MKIt::Container::Error => e
      # a network with containers attached is refused with 403 (forbidden), which is a conflict like the others
      halt 409, e.message if [403, 409].include?(e.status)
      halt 503, "container runtime not available: #{e.message}"
    end

    # what the runtime accepts as the name of a container or a network
    RUNTIME_NAME = /\A[a-zA-Z0-9][a-zA-Z0-9_.-]*\z/

    # the name of a container that exists (404 otherwise); the runtime does not say that it is not there
    def existing_container(name)
      found = RUNTIME_NAME.match?(name.to_s) && runtime.containers.find(name)
      halt 404, "Couldn't find Container '#{name}'" unless found
      name
    end

    # what the runtime said of a thing (404 when it said nothing: it is not there)
    # (the name is only asked to the runtime when it looks like one: what is sent goes into a path of its API)
    def inspected(kind, name, valid)
      found = valid.match?(name.to_s) ? from_runtime { yield name } : nil
      halt 404, "Couldn't find #{kind} '#{name}'" if found.nil?
      found
    end

    # "service 'a'", "services 'a', 'b'", or the first few and how many more: the list of owners can grow
    def service_names(owners, max = 3)
      names = owners.map { |o| "'#{o['service_name']}'" }
      shown = names.first(max).join(', ')
      return "service #{shown}" if names.size == 1

      names.size > max ? "services #{shown} and #{names.size - max} more" : "services #{shown}"
    end

    # the network, 404 when there is none (the runtime says nothing: a name that is not there answers nil)
    def existing_network(name)
      network = RUNTIME_NAME.match?(name.to_s) ? from_runtime { runtime.networks.detail(name) } : nil
      halt 404, "Couldn't find Network '#{name}'" unless network
      network
    end

    def prune
      MKIt::Prune.new(runtime, MKIt::UsedBy.new(services))
    end

    # the prune endpoints only look (dry_run=true) or remove
    def dry_run?
      params[:dry_run].to_s == 'true'
    end
  end
end
