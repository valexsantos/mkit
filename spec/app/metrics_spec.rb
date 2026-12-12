# frozen_string_literal: true

require 'spec_helper'
require 'mkit/app/helpers/metrics'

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

  describe 'what each pod uses' do
    let(:readings) do
      [{ service: 'web', pod: 'web-1', cpu_seconds: 12.5, memory_bytes: 4096, memory_limit_bytes: 134_217_728 },
       { service: 'db', pod: 'db-1', cpu_seconds: 0.25, memory_bytes: 8192, memory_limit_bytes: nil }]
    end

    it 'says the CPU as a counter and the memory as gauges, by service and pod' do
      text = metrics(pod_stats: readings)

      assert_includes text, "# TYPE mkit_pod_cpu_usage_seconds_total counter\n"
      assert_includes text, %(mkit_pod_cpu_usage_seconds_total{service="web",pod="web-1"} 12.5\n)
      assert_includes text, "# TYPE mkit_pod_memory_usage_bytes gauge\n"
      assert_includes text, %(mkit_pod_memory_usage_bytes{service="db",pod="db-1"} 8192\n)
      assert_includes text, "# TYPE mkit_pod_memory_limit_bytes gauge\n"
    end

    it 'says the limit only of the pods whose service has one' do
      text = metrics(pod_stats: readings)

      assert_includes text, %(mkit_pod_memory_limit_bytes{service="web",pod="web-1"} 134217728\n)
      refute_includes text, 'mkit_pod_memory_limit_bytes{service="db"'
    end

    it 'says nothing of it when no pod was read (the runtime is down, or nothing runs)' do
      text = metrics

      refute_includes text, 'mkit_pod_cpu_usage'
      refute_includes text, 'mkit_pod_memory'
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
