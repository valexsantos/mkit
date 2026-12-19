# frozen_string_literal: true

require 'time'
require 'mkit/version'
require 'mkit/container/errors'
require 'mkit/app/helpers/api_presenters'

module MKIt
  # GET /api/v1/overview: the whole picture in one answer (mkit, services, pods, host, container runtime).
  # What the runtime says of itself and what it stores is worked out by the daemon when asked, and can take seconds
  # (Podman takes a second to say its info and its version), so both go through a cache. The counts of containers and
  # images are not in it: they come from the lists, which are quick, so they are the ones of now.
  class Overview
    # services: the models; system: Container::System; containers, images: the Container::Containers and Images of the
    # runtime (their lists are counted); host: MKIt::Host; health: MKIt::Health;
    # database: MKIt::DatabaseStatus; cache: MKIt::TtlCache for what the runtime says of itself and the usage report;
    # readiness: MKIt::Readiness;
    # runtime: the name of the configured one (it is in `mkit`: the runtime's own part is empty when it does not answer)
    # rubocop:disable Metrics/ParameterLists, Metrics/MethodLength -- each one is a different source of the picture,
    # injected to be tested
    def initialize(services:, system:, containers:, images:, host:, health:, database:, cache:, started_at:, runtime:,
                   readiness:, now: -> { Time.now })
      @services = services.to_a
      @system = system
      @containers = containers
      @images = images
      @host = host
      @health = health
      @database = database
      @cache = cache
      @started_at = started_at
      @runtime = runtime
      @readiness = readiness
      @now = now
    end
    # rubocop:enable Metrics/ParameterLists, Metrics/MethodLength

    def to_h
      {
        'mkit' => mkit, 'services' => services, 'pods' => pods, 'host' => @host.snapshot, 'database' => @database.to_h,
        'docker' => docker
      }
    end

    private

    def mkit
      {
        'version' => MKIt::VERSION, 'runtime' => @runtime, 'started_at' => @started_at.utc.iso8601,
        'uptime_seconds' => (@now.call - @started_at).to_i, 'health' => @health.to_h,
        'readiness' => @readiness.to_h
      }
    end

    def known?
      @readiness.ready?
    end

    def services
      { 'total' => @services.size, 'by_status' => tally(@services.map { |srv| known? ? srv.status : ApiPresenters::UNKNOWN }) }
    end

    def pods
      phases = @services.flat_map { |srv| srv.pod.map { |pod| known? ? pod.phase : ApiPresenters::UNKNOWN } }
      { 'total' => phases.size, 'by_phase' => tally(phases) }
    end

    def tally(values)
      values.tally
    end

    # an unreachable runtime is a fact of the overview, not a failure of it
    def docker
      info = ApiPresenters.system(@cache.fetch(:system_info) { @system.info }).merge(counts)
      usage = @cache.fetch(:usage) { @system.usage }
      { 'available' => true }.merge(info).merge('usage' => ApiPresenters.usage(usage))
    rescue Container::Error => e
      { 'available' => false, 'error' => e.message }
    end

    # what the runtime has now (the rest of what it says of itself changes seldom)
    def counts
      all = @containers.list
      { 'containers_total' => all.size, 'containers_running' => all.count { |c| c.state.to_s == 'running' },
        'images' => @images.list.size }
    end
  end
end
