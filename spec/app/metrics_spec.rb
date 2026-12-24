# frozen_string_literal: true

require 'spec_helper'
require 'mkit/app/helpers/metrics'
require 'mkit/collector'
require 'mkit/dns_stats'

describe MKIt::Metrics do
  let(:pod) { { 'name' => 'web-1', 'phase' => 'RUNNING', 'restarts' => 2 } }
  let(:services) do
    [{ 'name' => 'web', 'status' => 'RUNNING', 'pods_total' => 1, 'pods_ready' => 1, 'pods' => [pod] },
     { 'name' => 'db', 'status' => 'STOPPED', 'pods_total' => 1, 'pods_ready' => 0, 'pods' => [pod.merge('name' => 'db-1', 'phase' => 'STOPPED')] }]
  end
  let(:host) { { 'cpus' => 4, 'load' => [0.5, 0.25, 0.1], 'memory' => { 'total' => 100, 'available' => 40, 'used' => 60 } } }
  let(:health) do
    { 'healthy' => false,
      'loops' => [{ 'name' => 'watchdog', 'healthy' => true, 'last_tick_at' => '2026-12-07T10:00:00Z' },
                  { 'name' => 'job_manager_1', 'healthy' => false, 'last_tick_at' => nil }] }
  end
  let(:database) { { 'bytes' => 4096, 'jobs' => { 'DONE' => 7, 'PROCESSING' => 1 }, 'oldest_processing_seconds' => 12 } }
  let(:runtime) { { 'containers_total' => 5, 'containers_running' => 3, 'images' => 9 } }

  def metrics(**over)
    MKIt::Metrics.new(**{ services: services, host: host, health: health, database: database, runtime: runtime, uptime: 90 }.merge(over)).to_s
  end

  describe 'why pods restart' do
    it 'says the time to be ready of each pod, and the restarts of a service by reason' do
      text = metrics(services: [services.first.merge('restart_reasons' => { 'liveness' => 2, 'oom' => 1 },
                                                    'pods' => [pod.merge('time_to_ready_seconds' => 12.5)])])

      assert_includes text, "# TYPE mkit_service_restarts_total counter\n"
      assert_includes text, %(mkit_service_restarts_total{service="web",reason="liveness"} 2\n)
      assert_includes text, %(mkit_service_restarts_total{service="web",reason="oom"} 1\n)
      assert_includes text, %(mkit_pod_time_to_ready_seconds{service="web",pod="web-1"} 12.5\n)
    end

    it 'says nothing for what is not known' do
      text = metrics

      refute_includes text, 'mkit_service_restarts_total'
      refute_includes text, 'mkit_pod_time_to_ready_seconds'
    end
  end

  describe 'what the DNS did' do
    let(:stats) { MKIt::DnsStats.new }

    it 'says the queries by type and result, and the wait for the resolver as a histogram' do
      stats.record('A', :answered)
      stats.record('A', :forwarded, seconds: 0.2)
      stats.record('A', :failed, seconds: 20)
      text = metrics(dns: stats.snapshot)

      assert_includes text, "# TYPE mkit_dns_queries_total counter\n"
      assert_includes text, %(mkit_dns_queries_total{type="A",result="answered"} 1\n)
      assert_includes text, %(mkit_dns_queries_total{type="A",result="failed"} 1\n)
      assert_includes text, "# TYPE mkit_dns_forward_duration_seconds histogram\n"
      assert_includes text, %(mkit_dns_forward_duration_seconds_bucket{le="0.1"} 0\n)
      assert_includes text, %(mkit_dns_forward_duration_seconds_bucket{le="0.25"} 1\n)
      assert_includes text, %(mkit_dns_forward_duration_seconds_bucket{le="+Inf"} 2\n)
      assert_includes text, "mkit_dns_forward_duration_seconds_sum 20.2\n"
      assert_includes text, "mkit_dns_forward_duration_seconds_count 2\n"
    end

    it 'says no wait when nothing was forwarded, and nothing when nobody asked' do
      stats.record('A', :answered)

      refute_includes metrics(dns: stats.snapshot), 'mkit_dns_forward_duration_seconds'
      refute_includes metrics(dns: described_class_stats), 'mkit_dns_'
      refute_includes metrics, 'mkit_dns_'
    end

    def described_class_stats
      MKIt::DnsStats.new.snapshot
    end
  end

  describe 'what the autoscaler is doing' do
    let(:found) { MKIt::HPA::Policy::Observation.new('waiting_window', 4, 42.26) }

    it 'says the state of each service that has it on as 1, the others as 0, and what it recommends and waits for' do
      text = metrics(autoscaler: { 'web' => found }, targets: { 'web' => 0.7 })

      assert_includes text, "# TYPE mkit_hpa_state gauge\n"
      assert_includes text, %(mkit_hpa_state{service="web",reason="waiting_window"} 1\n)
      assert_includes text, %(mkit_hpa_state{service="web",reason="steady"} 0\n)
      assert_includes text, %(mkit_hpa_recommended_replicas{service="web"} 4\n)
      assert_includes text, %(mkit_hpa_blocked_seconds{service="web"} 42.3\n)
      assert_includes text, %(mkit_hpa_target_ratio{service="web"} 0.7\n)
    end

    it 'leaves out what it does not know: no recommendation without a reading, no wait when it is not waiting' do
      text = metrics(autoscaler: { 'web' => MKIt::HPA::Policy::Observation.new('no_reading', nil, nil) })

      assert_includes text, %(mkit_hpa_state{service="web",reason="no_reading"} 1\n)
      refute_includes text, 'mkit_hpa_recommended_replicas'
      refute_includes text, 'mkit_hpa_blocked_seconds'
    end

    it 'says nothing when no service has an autoscaler' do
      refute_includes metrics, 'mkit_hpa_'
    end
  end

  describe 'the tags of a service' do
    it 'says each one as a series of its own with the value 1, to join to the others by service' do
      text = metrics(services: [services.first.merge('tags' => %w[load-test kafka]), services.last.merge('tags' => [])])

      assert_includes text, "# TYPE mkit_service_tag gauge\n"
      assert_includes text, %(mkit_service_tag{service="web",tag="load-test"} 1\n)
      assert_includes text, %(mkit_service_tag{service="web",tag="kafka"} 1\n)
      refute_includes text, 'mkit_service_tag{service="db"'
    end

    it 'says nothing when no service has tags' do
      refute_includes metrics, 'mkit_service_tag'
    end
  end

  describe 'what each pod uses' do
    def reading(**values)
      MKIt::Collector::Reading.new(**{ service: 'web', pod: 'web-1', container: 'c1', cpu_seconds: 12.5, memory_bytes: 4096 }.merge(values))
    end

    let(:readings) do
      [reading(cpu_cores: 0.2, cpu_request_cores: 0.25, cpu_limit_cores: 0.5, memory_request_bytes: 1024, memory_limit_bytes: 134_217_728),
       reading(service: 'db', pod: 'db-1', cpu_seconds: 0.25, memory_bytes: 8192)]
    end

    it 'says the CPU as a counter and the memory as gauges, by service and pod' do
      text = metrics(readings: readings)

      assert_includes text, "# TYPE mkit_pod_cpu_usage_seconds_total counter\n"
      assert_includes text, %(mkit_pod_cpu_usage_seconds_total{service="web",pod="web-1"} 12.5\n)
      assert_includes text, "# TYPE mkit_pod_memory_usage_bytes gauge\n"
      assert_includes text, %(mkit_pod_memory_usage_bytes{service="db",pod="db-1"} 8192\n)
    end

    it 'says what the service asks for, only for the pods whose service asks it' do
      text = metrics(readings: readings)

      assert_includes text, %(mkit_pod_cpu_request_cores{service="web",pod="web-1"} 0.25\n)
      assert_includes text, %(mkit_pod_cpu_limit_cores{service="web",pod="web-1"} 0.5\n)
      assert_includes text, %(mkit_pod_memory_request_bytes{service="web",pod="web-1"} 1024\n)
      assert_includes text, %(mkit_pod_memory_limit_bytes{service="web",pod="web-1"} 134217728\n)
      refute_includes text, 'mkit_pod_cpu_limit_cores{service="db"'
      refute_includes text, 'mkit_pod_memory_limit_bytes{service="db"'
    end

    it 'says the CPU in use against its limit (1 is held back by it), where there is a limit and a rate' do
      text = metrics(readings: readings)

      assert_includes text, %(mkit_pod_cpu_saturation_ratio{service="web",pod="web-1"} 0.4\n)
      refute_includes text, 'mkit_pod_cpu_saturation_ratio{service="db"'
    end

    it 'says the throttling only when it was read (the cgroup), as counters' do
      text = metrics(readings: [reading(periods: 82, throttled_periods: 81, throttled_seconds: 1.5), reading(pod: 'web-2')])

      assert_includes text, "# TYPE mkit_pod_cpu_throttled_periods_total counter\n"
      assert_includes text, %(mkit_pod_cpu_periods_total{service="web",pod="web-1"} 82\n)
      assert_includes text, %(mkit_pod_cpu_throttled_periods_total{service="web",pod="web-1"} 81\n)
      assert_includes text, %(mkit_pod_cpu_throttled_seconds_total{service="web",pod="web-1"} 1.5\n)
      refute_includes text, 'cpu_periods_total{service="web",pod="web-2"'
    end

    it 'says nothing of the throttling when no pod has it' do
      refute_match(/throttled|cpu_periods/, metrics(readings: readings))
    end

    it 'says nothing of it when no pod was read (the runtime is down, or nothing runs)' do
      text = metrics

      refute_includes text, 'mkit_pod_cpu'
      refute_includes text, 'mkit_pod_memory'
    end
  end

  describe 'what a service uses, and how it may grow' do
    it 'says the CPU of a service over what it requested' do
      text = metrics(utilization: { 'web' => 0.6, 'db' => nil })

      assert_includes text, "# TYPE mkit_service_cpu_utilization_ratio gauge\n"
      assert_includes text, %(mkit_service_cpu_utilization_ratio{service="web"} 0.6\n)
      refute_includes text, 'mkit_service_cpu_utilization_ratio{service="db"'
    end

    it 'says the pods a service keeps, and whether its autoscaler is on (only for the services that have one)' do
      text = metrics(replicas: { 'web' => { min: 2, max: 5, desired: 3 } }, hpa: { 'web' => 1, 'api' => 0 })

      assert_includes text, %(mkit_service_replicas{service="web",kind="desired"} 3\n)
      assert_includes text, "# TYPE mkit_service_hpa_enabled gauge\n"
      assert_includes text, %(mkit_service_hpa_enabled{service="web"} 1\n)
      assert_includes text, %(mkit_service_hpa_enabled{service="api"} 0\n)
      refute_includes text, 'mkit_service_hpa_enabled{service="db"'
    end

    it 'says the least and the most of pods of each service' do
      text = metrics(replicas: { 'web' => { min: 2, max: 5 }, 'db' => { min: 1, max: nil } })

      assert_includes text, %(mkit_service_replicas{service="web",kind="min"} 2\n)
      assert_includes text, %(mkit_service_replicas{service="web",kind="max"} 5\n)
      assert_includes text, %(mkit_service_replicas{service="db",kind="min"} 1\n)
      refute_includes text, 'mkit_service_replicas{service="db",kind="max"'
    end
  end

  describe 'how old what it says is' do
    it 'says the seconds since the pods were read' do
      assert_includes metrics(age: 3.5), "mkit_collector_age_seconds 3.5\n"
    end

    it 'says nothing before the first reading' do
      refute_includes metrics, 'mkit_collector_age_seconds'
    end
  end

  it 'says the version and the uptime' do
    text = metrics

    assert_includes text, %(mkit_info{version="#{MKIt::VERSION}"} 1\n)
    assert_includes text, "mkit_uptime_seconds 90\n"
  end

  it 'counts the services by status and the pods by phase' do
    text = metrics

    assert_includes text, %(mkit_services{status="RUNNING"} 1\n)
    assert_includes text, %(mkit_services{status="STOPPED"} 1\n)
    assert_includes text, %(mkit_pods{phase="RUNNING"} 1\n)
    assert_includes text, %(mkit_service_pods_ready{service="db"} 0\n)
  end

  it 'has the restarts of each pod as a counter' do
    text = metrics

    assert_includes text, "# TYPE mkit_pod_restarts_total counter\n"
    assert_includes text, %(mkit_pod_restarts_total{service="web",pod="web-1"} 2\n)
  end

  it 'says which loop is stuck, and leaves out the tick of one that never ticked' do
    text = metrics

    assert_includes text, %(mkit_loop_healthy{loop="watchdog"} 1\n)
    assert_includes text, %(mkit_loop_healthy{loop="job_manager_1"} 0\n)
    assert_includes text, %(mkit_loop_last_tick_timestamp_seconds{loop="watchdog"} #{Time.utc(2026, 12, 7, 10).to_i}\n)
    refute_match(/last_tick_timestamp_seconds\{loop="job_manager_1"\}/, text)
  end

  it 'has the jobs, the database and the host' do
    text = metrics

    assert_includes text, %(mkit_jobs{status="DONE"} 7\n)
    assert_includes text, "mkit_oldest_processing_job_seconds 12\n"
    assert_includes text, "mkit_database_bytes 4096\n"
    assert_includes text, %(mkit_host_load{window="5m"} 0.25\n)
    assert_includes text, "mkit_host_memory_available_bytes 40\n"
  end

  it 'counts the containers of the runtime' do
    text = metrics

    assert_includes text, "mkit_runtime_up 1\n"
    assert_includes text, %(mkit_runtime_containers{state="running"} 3\n)
    assert_includes text, %(mkit_runtime_containers{state="other"} 2\n)
  end

  it 'says the runtime is down, and nothing else of it, when it does not answer' do
    text = metrics(runtime: nil)

    assert_includes text, "mkit_runtime_up 0\n"
    refute_match(/mkit_runtime_containers|mkit_runtime_images/, text)
  end

  it 'leaves out what could not be read, it does not say zero' do
    text = metrics(host: { 'cpus' => 2, 'load' => nil, 'memory' => nil }, database: { 'bytes' => nil, 'jobs' => nil })

    refute_match(/mkit_host_load|mkit_host_memory|mkit_database_bytes|mkit_jobs|mkit_oldest/, text)
    assert_includes text, "mkit_host_cpus 2\n"
  end

  it 'escapes what a label may hold' do
    text = metrics(services: [services.first.merge('name' => %(a"b\\c\nd))])

    assert_includes text, %(mkit_service_pods{service="a\\"b\\\\c\\nd"} 1\n)
  end

  it 'writes the help and the type once per metric, before its samples' do
    text = metrics

    assert_equal 1, text.scan('# TYPE mkit_services gauge').size
    assert_operator text.index('# HELP mkit_services'), :<, text.index('mkit_services{')
  end
end
