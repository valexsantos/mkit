# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/container/models'
require 'mkit/app/helpers/api_presenters'

describe MKIt::ApiPresenters do
  NOW_P = Time.utc(2026, 11, 30, 12, 0, 0)

  PFrontend = Struct.new(:mode, :port, :ssl) do
    def ssl?
      ssl
    end
  end
  PIngress = Struct.new(:frontends)
  PLease = Struct.new(:ip)
  PPod = Struct.new(:name, :phase, :ready, :restart_count, :ip, :created_at, :started_at, :live, :next_restart_at,
                    :creation_error, :crash_count, :last_exit_code, :time_to_ready) do
    def restart_loop?
      crash_count.to_i >= 3
    end

    def ready?
      ready
    end

    def live?
      live
    end
  end
  PResource = Struct.new(:to_h) # the Resource of the database, which tells itself like this
  PVolume = Struct.new(:uri, :name, :path, :read_only)
  PService = Struct.new(:id, :name, :lease, :ingress, :pod, :status, :min_replicas, :resource, :volume, :tags, :restart_reasons) do
    def replicas = min_replicas

    def max_replicas = min_replicas + 2
  end

  def pod(name = 'web-1', **opts)
    attrs = { phase: 'RUNNING', ready: true, restarts: 0, ip: '10.0.0.5', created: NOW_P - 180, started: NOW_P - 120,
              live: true, next_restart: nil, error: nil, crashes: 0 }.merge(opts)
    PPod.new(name, attrs[:phase], attrs[:ready], attrs[:restarts], attrs[:ip], attrs[:created], attrs[:started],
             attrs[:live], attrs[:next_restart], attrs[:error], attrs[:crashes], attrs[:exit_code], attrs[:ready_in])
  end

  def service(pods, **opts)
    PService.new(opts.fetch(:id, 1), 'web', PLease.new('10.0.0.2'),
                 PIngress.new([PFrontend.new('http', 80, false), PFrontend.new('http', 443, true)]), pods,
                 opts.fetch(:status, 'RUNNING'), opts.fetch(:replicas, 1), opts[:resource], opts.fetch(:volumes, []), opts.fetch(:tags, []), opts.fetch(:restart_reasons, {}))
  end

  describe 'why pods restart' do
    it 'tells the last exit code and the time to be ready of a pod, and the restarts of a service by reason' do
      h = described_class.service(service([pod('web-1', exit_code: 137, ready_in: 12.3456)], restart_reasons: { 'oom' => 2 }), now: NOW_P)

      assert_equal 137, h['pods'].first['last_exit_code']
      assert_in_delta 12.346, h['pods'].first['time_to_ready_seconds'], 0.0001
      assert_equal({ 'oom' => 2 }, h['restart_reasons'])
    end

    it 'has none of them for a pod that never ended or is not ready' do
      pod_h = described_class.service(service([pod]), now: NOW_P)['pods'].first

      assert_nil pod_h['last_exit_code']
      assert_nil pod_h['time_to_ready_seconds']
    end
  end

  describe 'tags' do
    it 'tells the tags of the service' do
      assert_equal %w[load-test kafka], described_class.service(service([pod], tags: %w[load-test kafka]), now: NOW_P)['tags']
      assert_equal [], described_class.service(service([pod]), now: NOW_P)['tags']
    end
  end

  describe 'what is not known' do
    it 'tells the pod as UNKNOWN and not ready, and the service with no pod ready' do
      h = described_class.service(service([pod]), now: NOW_P, known: false)

      assert_equal 'UNKNOWN', h['status']
      assert_equal 0, h['pods_ready']
      assert_equal %w[UNKNOWN], h['pods'].map { |p| p['phase'] }.uniq
      assert_equal [false], h['pods'].map { |p| p['ready'] }.uniq
    end
  end

  describe '.pod' do
    it 'has the state, the times and the ages in seconds' do
      assert_equal(
        { 'name' => 'web-1', 'phase' => 'RUNNING', 'ready' => true, 'ip' => '10.0.0.5', 'restarts' => 0,
          'crash_count' => 0, 'restart_loop' => false, 'created_at' => '2026-11-30T11:57:00Z', 'started_at' => '2026-11-30T11:58:00Z', 'age_seconds' => 180,
          'up_seconds' => 120, 'next_restart_at' => nil, 'creation_error' => nil, 'last_exit_code' => nil, 'time_to_ready_seconds' => nil },
        described_class.pod(pod, now: NOW_P)
      )
    end

    it 'has no up time for a pod that is not running' do
      assert_nil described_class.pod(pod(live: false, phase: 'STOPPED'), now: NOW_P)['up_seconds']
    end

    it 'has the time of the next restart only while it is in the future' do
      soon = pod(phase: 'RESTARTING', live: false, next_restart: NOW_P + 12)
      past = pod(phase: 'RESTARTING', live: false, next_restart: NOW_P - 5)

      assert_equal '2026-11-30T12:00:12Z', described_class.pod(soon, now: NOW_P)['next_restart_at']
      assert_nil described_class.pod(past, now: NOW_P)['next_restart_at']
    end

    it 'has the creation error and tolerates a pod that was never created or started' do
      failed = pod(phase: 'FAILED', live: false, ip: nil, created: nil, started: nil, error: 'no such image')
      h = described_class.pod(failed, now: NOW_P)

      assert_equal 'no such image', h['creation_error']
      assert_nil h['age_seconds']
      assert_nil h['started_at']
    end
  end

  describe 'the restart loop' do
    it 'says how many times the pod crashed and whether that is a loop' do
      h = described_class.pod(pod(crashes: 4), now: NOW_P)

      assert_equal [4, true], h.values_at('crash_count', 'restart_loop')
      assert_equal [0, false], described_class.pod(pod, now: NOW_P).values_at('crash_count', 'restart_loop')
    end

    it 'counts the pods of a service that are in a loop' do
      srv = service([pod('a', crashes: 3), pod('b', crashes: 1), pod('c', crashes: 9)])

      assert_equal 2, described_class.service(srv, now: NOW_P)['pods_in_loop']
      assert_equal 0, described_class.service(service([]), now: NOW_P)['pods_in_loop']
    end
  end

  describe '.service' do
    it 'has the address, the ports and how many pods are ready' do
      h = described_class.service(service([pod('a'), pod('b', ready: false), pod('c', ready: false)]), now: NOW_P)

      assert_equal [1, 'web', '10.0.0.2', 'RUNNING'], h.values_at('id', 'name', 'ip', 'status')
      assert_equal [{ 'mode' => 'http', 'port' => 80, 'ssl' => false }, { 'mode' => 'http', 'port' => 443, 'ssl' => true }],
                   h['ports']
      assert_equal [1, 3], h.values_at('pods_ready', 'pods_total')
      assert_equal %w[a b c], h['pods'].map { |p| p['name'] }
    end

    it 'has the number of pods the service wants, which is not the number it has while a pod is replaced' do
      h = described_class.service(service([pod('a'), pod('b'), pod('c')], replicas: 2), now: NOW_P)

      assert_equal [2, 3], h.values_at('replicas', 'pods_total')
    end

    it 'has no autoscaler without its status, and the status as it was given with it' do
      status = { 'enabled' => true, 'desired' => 3, 'min' => 1, 'max' => 5, 'target' => 70, 'utilization' => 62.5 }

      assert_nil described_class.service(service([pod('a')]), now: NOW_P)['hpa']
      assert_equal status, described_class.service(service([pod('a')]), now: NOW_P, hpa: status)['hpa']
    end

    it 'has the resources of the service as it was defined: the bounds, the requests and the limits it has' do
      resource = PResource.new({ 'min_replicas' => 2, 'max_replicas' => 4, 'requests' => { 'cpu' => '500m', 'memory' => '512Mi' },
                                 'limits' => { 'memory' => '1Gi' } })
      h = described_class.service(service([pod('a')], resource: resource), now: NOW_P)

      assert_equal({ 'min_replicas' => 2, 'max_replicas' => 4, 'requests' => { 'cpu' => '500m', 'memory' => '512Mi' },
                     'limits' => { 'memory' => '1Gi' } }, h['resources'])
    end

    it 'has the bounds of a service that defined no resources, and no requests or limits' do
      h = described_class.service(service([pod('a')], replicas: 1), now: NOW_P)

      assert_equal({ 'min_replicas' => 1, 'max_replicas' => 3 }, h['resources'])
    end

    it 'has the volumes: where each one comes from, where it goes in the container, and whether it is read only' do
      volumes = [PVolume.new('volume://data:/var/lib/data', 'data', '/var/lib/data', false),
                 PVolume.new('/srv/conf:/etc/app:ro', '/srv/conf', '/etc/app', true)]
      h = described_class.service(service([pod('a')], volumes: volumes), now: NOW_P)

      assert_equal [{ 'uri' => 'volume://data:/var/lib/data', 'name' => 'data', 'path' => '/var/lib/data', 'read_only' => false },
                    { 'uri' => '/srv/conf:/etc/app:ro', 'name' => '/srv/conf', 'path' => '/etc/app', 'read_only' => true }],
                   h['volumes']
      assert_equal [], described_class.service(service([pod('a')]), now: NOW_P)['volumes']
    end

    it 'has the most pods the service may keep' do
      h = described_class.service(service([pod('a')], replicas: 2), now: NOW_P)

      assert_equal 4, h['max_replicas']
    end

    it 'is 0 of 0 for a service without pods' do
      h = described_class.service(service([]), now: NOW_P)

      assert_equal [0, 0, []], h.values_at('pods_ready', 'pods_total', 'pods')
    end

    it 'has no address while the service has no lease, and no ports without ingress' do
      srv = service([])
      srv.lease = nil
      srv.ingress = PIngress.new(nil)
      h = described_class.service(srv, now: NOW_P)

      assert_nil h['ip']
      assert_equal [], h['ports']
    end
  end

  describe 'what the runtime lists' do
    let(:owner) { { 'service_id' => 1, 'service_name' => 'web' } }

    it 'container' do
      c = MKIt::Container::ContainerSummary.new(id: 'abc', name: 'web-1', image: 'nginx', state: 'running',
                                                status: 'Up 2 minutes', created_at: NOW_P)

      assert_equal({ 'id' => 'abc', 'name' => 'web-1', 'image' => 'nginx', 'state' => 'running',
                     'status' => 'Up 2 minutes', 'created_at' => '2026-11-30T12:00:00Z', 'used_by' => owner },
                   described_class.container(c, owner))
    end

    it 'image, with the tags and the services that use it' do
      i = MKIt::Container::Image.new(id: 'sha256:1', tags: ['nginx:1'], bytes: 100, shared_size: nil, containers: 2,
                                     created_at: NOW_P)
      h = described_class.image(i, [owner])

      assert_equal [['nginx:1'], 100, nil, 2, [owner]], h.values_at('tags', 'bytes', 'shared_bytes', 'containers', 'used_by')
    end

    it 'network, without its containers, and whether the runtime owns it' do
      n = MKIt::Container::NetworkInfo.new(id: 'abc', name: 'bridge', driver: 'bridge', scope: 'local', internal: false,
                                           subnets: [{ 'subnet' => '172.17.0.0/16', 'gateway' => '172.17.0.1' }],
                                           created_at: NOW_P, containers: nil)
      h = described_class.network(n, [owner])

      assert_equal ['abc', 'bridge', 'bridge', 'local', false, true, [owner]],
                   h.values_at('id', 'name', 'driver', 'scope', 'internal', 'predefined', 'used_by')
      assert_equal [{ 'subnet' => '172.17.0.0/16', 'gateway' => '172.17.0.1' }], h['subnets']
      refute h.key?('containers')
    end

    it 'network with its containers' do
      n = MKIt::Container::NetworkInfo.new(id: 'abc', name: 'mkit', driver: 'bridge', scope: 'local', internal: false,
                                           subnets: [], created_at: NOW_P,
                                           containers: [{ 'name' => 'web-1', 'ip' => '172.19.0.2' }])
      h = described_class.network(n, [], with_containers: true)

      assert_equal false, h['predefined']
      assert_equal [{ 'name' => 'web-1', 'ip' => '172.19.0.2', 'used_by' => nil }], h['containers']
    end

    it 'network with the service that owns each container, when there is one' do
      n = MKIt::Container::NetworkInfo.new(id: 'abc', name: 'mkit', driver: 'bridge', scope: 'local', internal: false,
                                           subnets: [], created_at: NOW_P,
                                           containers: [{ 'name' => 'web-1', 'ip' => '172.19.0.2' },
                                                        { 'name' => 'ext', 'ip' => nil }])
      h = described_class.network(n, [], with_containers: true, container_owners: { 'web-1' => owner })

      assert_equal [owner, nil], h['containers'].map { |c| c['used_by'] }
    end

    it 'volume' do
      v = MKIt::Container::VolumeInfo.new(name: 'data', driver: 'local', mountpoint: '/v/data', bytes: 5, ref_count: 1,
                                          created_at: NOW_P)
      h = described_class.volume(v, [])

      assert_equal ['data', 'local', 5, 1, []], h.values_at('name', 'driver', 'bytes', 'ref_count', 'used_by')
    end

    it 'what the runtime stores, by kind' do
      cat = ->(t) { MKIt::Container::UsageCategory.new(total: t, active: 1, bytes: 10 * t, reclaimable: 3) }
      usage = MKIt::Container::DiskUsage.new(images: cat.call(1), containers: cat.call(2), volumes: cat.call(3),
                                             build_cache: cat.call(0))

      assert_equal({ 'total' => 2, 'active' => 1, 'bytes' => 20, 'reclaimable' => 3 }, described_class.usage(usage)['containers'])
      assert_equal %w[build_cache containers images volumes], described_class.usage(usage).keys.sort
    end

    it 'the daemon' do
      info = MKIt::Container::SystemInfo.new(name: 'host', version: '29', api_version: '1.57', os: 'Linux',
                                             kernel: '5', driver: 'overlay2', root_dir: '/d', cpus: 2, memory: 1000,
                                             containers_total: 3, containers_running: 1, images: 4)
      h = described_class.system(info)

      assert_equal ['29', '1.57', 'overlay2', 2, 1000], h.values_at('version', 'api_version', 'driver', 'cpus', 'memory')
      assert_equal [3, 1, 4], h.values_at('containers_total', 'containers_running', 'images')
    end
  end
end
