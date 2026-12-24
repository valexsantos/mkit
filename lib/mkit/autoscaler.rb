# frozen_string_literal: true

require 'mkit/autoscaler/settings'
require 'mkit/hpa/policy'
require 'mkit/ticker'

module MKIt
  # Gives a service the number of pods its CPU asks for. Every `interval` seconds, for each service that has its
  # autoscaler on, it reads what the Collector has of the CPU its pods use (only the pods that were ready before the
  # warm-up), asks its HPA::Policy and, when the answer is a number, publishes it as a scale_service job. That job is the
  # only way the desired replicas are written, so what the supervisor then settles is what the operator or this loop asked.
  #
  # Nothing is decided (and nothing is recorded for the policy) while the pods are not what the service wants, or a job
  # that changes them is waiting: a rollout, a scale, pods being created or retired. A reading that is missing does not
  # count as a recommendation either.
  class Autoscaler
    # what changes the pods of a service: asking for more or fewer while they are on the way would count them twice
    BUSY = %i[scale_service rollout_service rollout_next create_pod_saga replace_pod_saga retire_pod_saga].freeze

    # collector: what answers utilization(service, ready_since:); services: the ones that have the autoscaler on;
    # ready: false while the daemon does not know its pods (the runtime is away); clock: a Time
    def initialize(collector:, services: -> { ::Service.where(hpa_enabled: true).to_a }, settings: Autoscaler.settings,
                   ready: -> { true }, clock: -> { Time.now })
      @collector = collector
      @services = services
      @settings = settings
      @ready = ready
      @clock = clock
      @policies = {}
      @observations = {}
    end

    def ticker
      @ticker ||= Ticker.new(name: 'autoscaler', interval: @settings.dig('interval')) { tick }
    end

    def start
      ticker.start
    end

    def stop
      ticker.stop
    end

    # One decision for each service that has the autoscaler on.
    # What each service that has the autoscaler on was found at its last tick: { name => HPA::Policy::Observation } (the
    # state, the recommendation before it was stabilized and the time left to wait). It is kept in memory, as the
    # windows are: it begins again with the daemon.
    def observations
      @observations.dup
    end

    def tick
      return unless @ready.call

      services = @services.call
      forget_all_but(services)
      services.each { |service| scale(service) }
    end

    private

    # a failing service must not stop the others
    def scale(service)
      return observe(service, busy) unless service.settled? && BUSY.none? { |topic| MkitJob.pending?(topic, service.id) }

      wanted = decide(service)
      observe(service, policy_of(service).last)
      return if wanted.nil?

      MkitJob.publish(topic: :scale_service, service_id: service.id, data: { replicas: wanted, source: 'hpa' })
    rescue StandardError => e
      MKItLogger.error("autoscaler could not handle service #{service.name}: #{e.class}: #{e.message}")
    end

    def decide(service)
      now = @clock.call
      utilization = @collector.utilization(service.name, ready_since: now - @settings.dig('warmup'))
      policy_of(service).decide(current: service.active_pods.size, utilization: utilization, now: now.to_f,
                                last_scaled_at: service.last_scaled_at&.to_f)
    end

    # the pods are not what the service wants, or a job is changing them: nothing is decided
    def busy
      HPA::Policy::Observation.new('busy', nil, nil)
    end

    def observe(service, observation)
      @observations[service.name] = observation if observation
    end

    # one policy for each service, with its history; a new one when what it was made with changed
    def policy_of(service)
      made_with = [service.autoscale.to_a, service.resource.min_replicas, service.resource.max_replicas]
      saved = @policies[service.id]
      return saved.last if saved && saved.first == made_with

      policy = HPA::Policy.new(autoscale: service.autoscale, min: made_with[1], max: made_with[2],
                               tolerance: @settings.dig('tolerance'))
      @policies[service.id] = [made_with, policy]
      policy
    end

    # a service that left (the autoscaler was turned off, or it was removed) starts its windows again if it comes back
    def forget_all_but(services)
      ids = services.map(&:id)
      @policies.delete_if { |id, _| !ids.include?(id) }
      @observations.delete_if { |name, _| services.none? { |service| service.name == name } }
    end
  end
end
