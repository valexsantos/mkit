# frozen_string_literal: true

require 'time'
require 'mkit/version'
require 'mkit/container/errors'
require 'mkit/app/helpers/api_presenters'

module MKIt
  # GET /api/v1/overview: the whole picture in one answer (mkit, services, pods, host, container runtime).
  # What the runtime stores is worked out by the daemon when asked and can take seconds, so it goes through a cache.
  class Overview
    # services: the models; system: Container::System; host: MKIt::Host; health: MKIt::Health;
    # database: MKIt::DatabaseStatus; cache: MKIt::TtlCache for the usage report;
    # runtime: the name of the configured one (it is in `mkit`, not in the runtime's own part, because that part is empty when the runtime does not answer)
    # rubocop:disable Metrics/ParameterLists -- each one is a different source of the picture, injected to be tested
    def initialize(services:, system:, host:, health:, database:, cache:, started_at:, runtime:, now: -> { Time.now })
      @services = services.to_a
      @system = system
      @host = host
      @health = health
      @database = database
      @cache = cache
      @started_at = started_at
      @runtime = runtime
      @now = now
    end
    # rubocop:enable Metrics/ParameterLists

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
        'uptime_seconds' => (@now.call - @started_at).to_i, 'health' => @health.to_h
      }
    end

    def services
      { 'total' => @services.size, 'by_status' => tally(@services.map(&:status)) }
    end

    def pods
      phases = @services.flat_map { |srv| srv.pod.map(&:phase) }
      { 'total' => phases.size, 'by_phase' => tally(phases) }
    end

    def tally(values)
      values.tally
    end

    # an unreachable runtime is a fact of the overview, not a failure of it
    def docker
      info = ApiPresenters.system(@system.info)
      usage = @cache.fetch(:usage) { @system.usage }
      { 'available' => true }.merge(info).merge('usage' => ApiPresenters.usage(usage))
    rescue Container::Error => e
      { 'available' => false, 'error' => e.message }
    end
  end
end
