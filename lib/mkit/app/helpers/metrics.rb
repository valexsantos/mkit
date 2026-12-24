# frozen_string_literal: true

require 'mkit/version'
require 'mkit/hpa/policy'

module MKIt
  # What GET /metrics says, in the text format of Prometheus (version 0.0.4). It is made of the plain hashes the API
  # already has (ApiPresenters, Health#to_h, DatabaseStatus#to_h, Host#snapshot), so it only reads: the history is kept
  # by whoever scrapes it. Whatever could not be read (nil) is left out, not said as zero.
  class Metrics
    CONTENT_TYPE = 'text/plain; version=0.0.4; charset=utf-8'

    # services: [ApiPresenters.service]; host, health, database: the hashes of the overview; runtime:
    # ApiPresenters.system, nil when the runtime does not answer; uptime in seconds. What the pods use comes from the
    # collector (MKIt::Collector): readings are its Readings, age the seconds since it read, utilization the CPU in use
    # over the requested of each service ({ name => ratio or nil }), replicas { name => { min:, max:, desired: } }, hpa { name => 1 or 0 } for
    # the services that have an autoscaler (1: on). autoscaler: what it found of each service that has it on ({ name =>
    # HPA::Policy::Observation }), targets { name => the CPU target as a ratio } for the ones that have the block.
    # rubocop:disable Metrics/ParameterLists -- each one is a different source of the picture, injected to be tested
    def initialize(services:, host:, health:, database:, runtime:, uptime:, readings: [], age: nil, utilization: {}, replicas: {}, hpa: {},
                   autoscaler: {}, targets: {}, dns: nil)
      @services = services
      @readings = readings
      @age = age
      @utilization = utilization
      @replicas = replicas
      @hpa = hpa
      @autoscaler = autoscaler
      @targets = targets
      @dns = dns
      @host = host
      @health = health
      @database = database
      @runtime = runtime
      @uptime = uptime
      @families = []
    end
    # rubocop:enable Metrics/ParameterLists

    def to_s
      @families = []
      mkit
      services
      pods
      pod_usage
      pod_resources
      pod_throttling
      service_scale
      autoscaler
      collector
      dns
      loops
      jobs
      host
      runtime
      @families.map { |family| render(*family) }.join
    end

    private

    # a family is its name, type, help and samples ([[labels, value]]); one without samples is not said
    def family(name, type, help, samples)
      samples = samples.reject { |_, value| value.nil? }
      @families << [name, type, help, samples] unless samples.empty?
    end

    def gauge(name, help, samples)
      family("mkit_#{name}", 'gauge', help, samples)
    end

    def mkit
      gauge('info', 'The version of mkit that is running (always 1).', [[{ version: MKIt::VERSION }, 1]])
      gauge('uptime_seconds', 'Seconds since the daemon started.', [[{}, @uptime]])
    end

    def services
      gauge('services', 'Services by status.', counted(@services.map { |s| s['status'] }, :status))
      gauge('service_pods', 'Pods of a service.', per_service('pods_total'))
      gauge('service_pods_ready', 'Pods of a service that are ready.', per_service('pods_ready'))
      gauge('service_tag', 'A tag of a service (always 1): join it to the other series by service.',
            @services.flat_map { |s| Array(s['tags']).map { |tag| [{ service: s['name'], tag: tag }, 1] } })
    end

    def pods
      all = @services.flat_map { |s| s['pods'].map { |pod| [s['name'], pod] } }
      gauge('pods', 'Pods by phase.', counted(all.map { |_, pod| pod['phase'] }, :phase))
      family('mkit_pod_restarts_total', 'counter', 'Times the daemon restarted a pod.',
             all.map { |service, pod| [{ service: service, pod: pod['name'] }, pod['restarts']] })
      gauge('pod_time_to_ready_seconds', 'Seconds a pod took to be ready since its container started (none while it is not).',
            all.map { |service, pod| [{ service: service, pod: pod['name'] }, pod['time_to_ready_seconds']] })
      family('mkit_service_restarts_total', 'counter', 'Restarts of the pods of a service, by why the container ended.',
             @services.flat_map { |s| (s['restart_reasons'] || {}).map { |reason, n| [{ service: s['name'], reason: reason }, n] } })
    end

    # what the container of each pod uses; the samples that are nil (no limit, nothing read) are not said
    def pod_usage
      family('mkit_pod_cpu_usage_seconds_total', 'counter', 'CPU time the container of a pod has used, in seconds.',
             by_pod(&:cpu_seconds))
      gauge('pod_memory_usage_bytes', 'Memory the container of a pod holds, without the cache the kernel can take back.',
            by_pod(&:memory_bytes))
    end

    # what the service of a pod asks for, and how much of the CPU limit the pod is using (1: held back by it)
    def pod_resources
      gauge('pod_cpu_request_cores', 'CPU the service of a pod requests, in cores.', by_pod(&:cpu_request_cores))
      gauge('pod_cpu_limit_cores', 'CPU limit of the service of a pod, in cores (a service without one has none).',
            by_pod(&:cpu_limit_cores))
      gauge('pod_cpu_saturation_ratio', 'CPU in use over the CPU limit of a pod: near 1 it is held back by the limit.',
            by_pod { |r| r.cpu_cores && r.cpu_limit_cores && r.cpu_cores / r.cpu_limit_cores })
      gauge('pod_memory_request_bytes', 'Memory the service of a pod requests.', by_pod(&:memory_request_bytes))
      gauge('pod_memory_limit_bytes', 'Memory limit of the service of a pod (a pod of a service without one has none).',
            by_pod(&:memory_limit_bytes))
    end

    # read from the cgroup of the container (collector.throttling: cgroup); the runtime API says zero for it
    def pod_throttling
      family('mkit_pod_cpu_periods_total', 'counter', 'Periods of the CPU quota of a pod.', by_pod(&:periods))
      family('mkit_pod_cpu_throttled_periods_total', 'counter', 'Periods of the CPU quota in which a pod was held back.',
             by_pod(&:throttled_periods))
      family('mkit_pod_cpu_throttled_seconds_total', 'counter', 'Seconds a pod was held back by its CPU limit.',
             by_pod(&:throttled_seconds))
    end

    def by_pod
      @readings.map { |reading| [{ service: reading.service, pod: reading.pod }, yield(reading)] }
    end

    def service_scale
      gauge('service_cpu_utilization_ratio', 'CPU the pods of a service use over what they requested (1: all of it).',
            @utilization.map { |service, ratio| [{ service: service }, ratio] })
      gauge('service_replicas', 'Least, most and desired (the pods it keeps) pods of a service.',
            @replicas.flat_map { |service, range| range.map { |kind, value| [{ service: service, kind: kind }, value] } })
      gauge('service_hpa_enabled', '1 when the autoscaler of a service is on, 0 when it is off.',
            @hpa.map { |service, enabled| [{ service: service }, enabled] })
    end

    # what the autoscaler is doing and why (see docs/autoscaling.md); only for the services that have it on
    def autoscaler
      gauge('hpa_target_ratio', 'The CPU the autoscaler of a service aims at, over what its pods requested (1: all of it).',
            @targets.map { |service, ratio| [{ service: service }, ratio] })
      gauge('hpa_state', 'What the autoscaler of a service is doing: 1 for the state it is in, 0 for the others.',
            @autoscaler.flat_map { |service, found| states(service, found) })
      gauge('hpa_recommended_replicas', 'The pods the CPU asks for, before the windows hold it (none without a reading).',
            @autoscaler.map { |service, found| [{ service: service }, found.recommended] })
      gauge('hpa_blocked_seconds', 'Seconds the autoscaler of a service still waits before it acts on what it wants.',
            @autoscaler.map { |service, found| [{ service: service }, found.blocked_seconds&.round(1)] })
    end

    def states(service, found)
      HPA::Policy::STATES.map { |state| [{ service: service, reason: state }, state == found.state ? 1 : 0] }
    end

    # what the DNS of MKit has answered (MKIt::DnsStats#snapshot); not said when nobody asked it anything
    def dns
      return unless @dns

      family('mkit_dns_queries_total', 'counter', 'Queries the DNS of mkit answered, by the type asked and what it did.',
             @dns.queries.map { |(type, result), n| [{ type: type, result: result }, n] })
      histogram('mkit_dns_forward_duration_seconds', 'Seconds the DNS waited for the resolver of the system.', @dns.forward)
    end

    def histogram(name, help, found)
      return if found.observed.zero?

      samples = found.buckets.map { |bound, n| [{ le: bound }, n, '_bucket'] }
      samples += [[{ le: '+Inf' }, found.observed, '_bucket'], [{}, found.seconds.round(6), '_sum'], [{}, found.observed, '_count']]
      family(name, 'histogram', help, samples)
    end

    def collector
      gauge('collector_age_seconds', 'Seconds since the pods were read for these numbers.', [[{}, @age&.round(3)]])
    end

    def loops
      lines = @health['loops']
      gauge('loop_healthy', '1 when a loop of the daemon is ticking, 0 when it is stuck.',
            lines.map { |l| [{ loop: l['name'] }, l['healthy'] ? 1 : 0] })
      gauge('loop_last_tick_timestamp_seconds', 'When a loop of the daemon last ticked (unix time).',
            lines.map { |l| [{ loop: l['name'] }, l['last_tick_at'] && Time.iso8601(l['last_tick_at']).to_i] })
    end

    def jobs
      gauge('jobs', 'Jobs by status.', (@database['jobs'] || {}).map { |status, n| [{ status: status }, n] })
      gauge('oldest_processing_job_seconds', 'Seconds the job that is processing for longest has been at it.',
            [[{}, @database['oldest_processing_seconds']]])
      gauge('database_bytes', 'Size of the database file.', [[{}, @database['bytes']]])
    end

    def host
      load = @host['load'] || []
      gauge('host_load', 'Load average of the host.',
            %w[1m 5m 15m].zip(load).map { |window, value| [{ window: window }, value] })
      gauge('host_cpus', 'CPUs of the host.', [[{}, @host['cpus']]])
      memory = @host['memory'] || {}
      gauge('host_memory_total_bytes', 'Memory of the host.', [[{}, memory['total']]])
      gauge('host_memory_available_bytes', 'Memory of the host that can be used.', [[{}, memory['available']]])
    end

    def runtime
      gauge('runtime_up', '1 when the container runtime answers.', [[{}, @runtime ? 1 : 0]])
      return unless @runtime

      gauge('runtime_containers', 'Containers of the runtime by state.',
            [[{ state: 'running' }, @runtime['containers_running']],
             [{ state: 'other' }, difference(@runtime['containers_total'], @runtime['containers_running'])]])
      gauge('runtime_images', 'Images of the runtime.', [[{}, @runtime['images']]])
    end

    def counted(values, label)
      values.tally.map { |value, count| [{ label => value }, count] }
    end

    def per_service(key)
      @services.map { |s| [{ service: s['name'] }, s[key]] }
    end

    def difference(total, part)
      total && part && total - part
    end

    def render(name, type, help, samples)
      lines = ["# HELP #{name} #{help}", "# TYPE #{name} #{type}"]
      lines += samples.map { |labels, value, suffix| "#{name}#{suffix}#{labels_of(labels)} #{value}" }
      "#{lines.join("\n")}\n"
    end

    def labels_of(labels)
      return '' if labels.empty?

      "{#{labels.map { |key, value| %(#{key}="#{escape(value)}") }.join(',')}}"
    end

    def escape(value)
      value.to_s.gsub('\\', '\\\\\\\\').gsub('"', '\\"').gsub("\n", '\\n')
    end
  end
end
