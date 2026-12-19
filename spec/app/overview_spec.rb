# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/version'
require 'mkit/ttl_cache'
require 'mkit/container/models'
require 'mkit/container/errors'
require 'mkit/app/helpers/overview'

describe MKIt::Overview do
  OvPod = Struct.new(:phase)
  OvService = Struct.new(:status, :pod)

  STARTED = Time.utc(2026, 11, 30, 10, 0, 0)
  NOW_OV = Time.utc(2026, 11, 30, 12, 30, 5)

  def category(total)
    MKIt::Container::UsageCategory.new(total: total, active: 1, bytes: 10 * total, reclaimable: 2)
  end

  let(:system) do
    info = MKIt::Container::SystemInfo.new(name: 'h', version: '29.10.1', api_version: '1.57', os: 'Linux', kernel: '5',
                                           driver: 'overlay2', root_dir: '/d', cpus: 2, memory: 100, containers_total: 3,
                                           containers_running: 1, images: 2)
    usage = MKIt::Container::DiskUsage.new(images: category(2), containers: category(3), volumes: category(1),
                                           build_cache: category(0))
    stub('system', info: info, usage: usage)
  end
  def container(state)
    MKIt::Container::ContainerSummary.new(id: state, name: state, image: 'i', state: state, status: state, created_at: NOW_OV)
  end

  let(:containers) { stub('containers', list: [container('running'), container('exited'), container('exited')]) }
  let(:images) { stub('images', list: [stub('image'), stub('image')]) }
  let(:host) { stub('host', snapshot: { 'cpus' => 2, 'load' => [0.1, 0.2, 0.3], 'memory' => nil }) }
  let(:health) { stub('health', to_h: { 'healthy' => true, 'loops' => [] }) }
  let(:readiness) { stub('readiness', ready?: true, to_h: { 'ready' => true, 'waiting' => 0, 'checks' => [] }) }
  let(:database) { stub('database', to_h: { 'path' => '/var/lib/mkit/development.sqlite', 'volatile' => false }) }
  let(:cache) { MKIt::TtlCache.new(ttl: 60, clock: -> { NOW_OV }) }
  let(:services) do
    [OvService.new('RUNNING', [OvPod.new('RUNNING'), OvPod.new('STARTING')]), OvService.new('RUNNING', [OvPod.new('RUNNING')]),
     OvService.new('STOPPED', [])]
  end

  def overview(**over)
    described_class.new(**{ services: services, system: system, containers: containers, images: images, host: host, health: health, cache: cache, database: database,
                            started_at: STARTED, runtime: 'docker', readiness: readiness, now: -> { NOW_OV } }.merge(over)).to_h
  end

  it 'says which runtime mkit drives, also when the runtime does not answer' do
    assert_equal 'docker', overview['mkit']['runtime']
    down = stub('system')
    down.stubs(:info).raises(MKIt::Container::Error, 'no socket')
    assert_equal 'podman', overview(system: down, runtime: 'podman')['mkit']['runtime']
  end

  it 'says which mkit it is, since when and how long it has been up, with the health of its loops' do
    h = overview['mkit']

    assert_equal MKIt::VERSION, h['version']
    assert_equal '2026-11-30T10:00:00Z', h['started_at']
    assert_equal 9005, h['uptime_seconds']
    assert_equal({ 'healthy' => true, 'loops' => [] }, h['health'])
  end

  it 'says whether the daemon is ready, and tells every state as unknown while it is not' do
    away = stub('readiness', ready?: false, to_h: { 'ready' => false, 'waiting' => 2, 'checks' => [] })
    h = overview(readiness: away)

    assert_equal 2, h['mkit']['readiness']['waiting']
    assert_equal({ 'UNKNOWN' => 3 }, h['services']['by_status'])
    assert_equal({ 'UNKNOWN' => 3 }, h['pods']['by_phase'])
  end

  it 'has the database as it says itself' do
    assert_equal({ 'path' => '/var/lib/mkit/development.sqlite', 'volatile' => false }, overview['database'])
  end

  it 'counts the services by status and the pods by phase' do
    h = overview

    assert_equal({ 'total' => 3, 'by_status' => { 'RUNNING' => 2, 'STOPPED' => 1 } }, h['services'])
    assert_equal({ 'total' => 3, 'by_phase' => { 'RUNNING' => 2, 'STARTING' => 1 } }, h['pods'])
  end

  it 'has zero and nothing to count without services' do
    h = overview(services: [])

    assert_equal({ 'total' => 0, 'by_status' => {} }, h['services'])
    assert_equal({ 'total' => 0, 'by_phase' => {} }, h['pods'])
  end

  it 'has the host' do
    assert_equal [2, nil], overview['host'].values_at('cpus', 'memory')
  end

  it 'has the daemon and what it stores' do
    docker = overview['docker']

    assert_equal [true, '29.10.1', 'overlay2'], docker.values_at('available', 'version', 'driver')
    assert_equal({ 'total' => 3, 'active' => 1, 'bytes' => 30, 'reclaimable' => 2 }, docker['usage']['containers'])
  end

  it 'asks the daemon for what it stores once inside the cache ttl, not on every call' do
    system.expects(:usage).once.returns(system.usage)
    overview
    overview
  end

  describe 'what the runtime says of itself' do
    it 'asks for it once inside the cache ttl: some runtimes take a second to say it' do
      system.expects(:info).once.returns(system.info)
      overview
      overview
    end

    it 'counts the containers and the images from their lists, on every call, not from what the cache holds' do
      first = overview['docker']

      assert_equal [3, 1, 2], first.values_at('containers_total', 'containers_running', 'images')

      containers.stubs(:list).returns([container('running'), container('running')])
      images.stubs(:list).returns([stub('image')])
      second = overview['docker']

      assert_equal [2, 2, 1], second.values_at('containers_total', 'containers_running', 'images')
      assert_equal first['version'], second['version']
    end

    it 'says that docker is not available when a list fails' do
      containers.stubs(:list).raises(MKIt::Container::Error, 'cannot reach socket')

      assert_equal({ 'available' => false, 'error' => 'cannot reach socket' }, overview['docker'])
    end
  end

  describe 'when the container runtime does not answer' do
    before { system.stubs(:info).raises(MKIt::Container::Error, 'cannot reach socket /var/run/docker.sock') }

    it 'still answers, and says that docker is not available and why' do
      h = overview

      assert_equal({ 'available' => false, 'error' => 'cannot reach socket /var/run/docker.sock' }, h['docker'])
      assert_equal 3, h['services']['total']
      assert_equal MKIt::VERSION, h['mkit']['version']
    end
  end
end
