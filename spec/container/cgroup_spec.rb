# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require 'mkit/container/docker/containers'
require 'mkit/container/podman/containers'

# Podman says zero for the throttling in its API: it is in the cgroup of the container, which libpod says where is, and `stats` reads it
describe 'the cgroup of a Podman container' do
  let(:client) { mock('client') }
  let(:stats_payload) { PodmanFixtures.listing('container_stats') }
  let(:cpu_stat) { "usage_usec 10\nnr_periods 82\nnr_throttled 81\nthrottled_usec 1535527\n" }

  describe 'Podman' do
    def podman(**options)
      MKIt::Container::Podman::Containers.new(client, **options)
    end

    it 'is the one libpod says (the compatible inspect does not have it)' do
      client.expects(:get).with('/v4.0.0/libpod/containers/abc/json')
            .returns('State' => { 'CgroupPath' => '/machine.slice/libpod-x.scope' })

      assert_equal '/machine.slice/libpod-x.scope', podman.cgroup_path('abc')
    end

    it 'is nil for a container that does not exist, or one libpod gives no cgroup' do
      client.stubs(:get).with('/v4.0.0/libpod/containers/gone/json').returns(nil)
      client.stubs(:get).with('/v4.0.0/libpod/containers/none/json').returns('State' => {})

      assert_equal [nil, nil], [podman.cgroup_path('gone'), podman.cgroup_path('none')]
    end
  end

  describe 'stats' do
    before do
      @root = Dir.mktmpdir
      FileUtils.mkdir_p(File.join(@root, 'machine.slice/libpod-x.scope'))
      File.write(File.join(@root, 'machine.slice/libpod-x.scope/cpu.stat'), cpu_stat)
    end

    after { FileUtils.remove_entry(@root) }

    def asks_for_the_stats
      client.expects(:get).with('/containers/abc/stats', { stream: false, 'one-shot': true }).returns(stats_payload)
    end

    it 'has the throttling of the cgroup when the daemon reads it' do
      asks_for_the_stats
      client.stubs(:get).with('/v4.0.0/libpod/containers/abc/json')
            .returns('State' => { 'CgroupPath' => '/machine.slice/libpod-x.scope' })

      stats = MKIt::Container::Podman::Containers.new(client, cgroup_root: @root).stats('abc')

      assert_equal [82, 81, 1.535527], [stats.periods, stats.throttled_periods, stats.throttled_seconds]
    end

    it 'has no throttling when the runtime does not say the cgroup, and the CPU and memory all the same' do
      asks_for_the_stats
      client.stubs(:get).with('/v4.0.0/libpod/containers/abc/json').returns(nil)

      stats = MKIt::Container::Podman::Containers.new(client, cgroup_root: @root).stats('abc')

      assert_nil stats.periods
      refute_nil stats.cpu_seconds
    end

    it 'says once, not at every reading, that it could not read the cgroup (the daemon is not on the host of the runtime, or cgroup v1)' do
      client.stubs(:get).with('/containers/abc/stats', { stream: false, 'one-shot': true }).returns(stats_payload)
      client.stubs(:get).with('/v4.0.0/libpod/containers/abc/json')
            .returns('State' => { 'CgroupPath' => '/machine.slice/libpod-gone.scope' })
      MKItLogger.expects(:warn).once
      containers = MKIt::Container::Podman::Containers.new(client, cgroup_root: @root)

      3.times { containers.stats('abc') }
    end

    it 'says it as well when the runtime does not say the cgroup' do
      client.stubs(:get).with('/containers/abc/stats', { stream: false, 'one-shot': true }).returns(stats_payload)
      client.stubs(:get).with('/v4.0.0/libpod/containers/abc/json').returns(nil)
      MKItLogger.expects(:warn).once
      containers = MKIt::Container::Podman::Containers.new(client, cgroup_root: @root)

      2.times { containers.stats('abc') }
    end

    it 'does not say it when the throttling was read' do
      client.stubs(:get).with('/containers/abc/stats', { stream: false, 'one-shot': true }).returns(stats_payload)
      client.stubs(:get).with('/v4.0.0/libpod/containers/abc/json')
            .returns('State' => { 'CgroupPath' => '/machine.slice/libpod-x.scope' })
      MKItLogger.expects(:warn).never

      MKIt::Container::Podman::Containers.new(client, cgroup_root: @root).stats('abc')
    end

    it 'has no throttling when the cgroup cannot be read' do
      asks_for_the_stats
      client.stubs(:get).with('/v4.0.0/libpod/containers/abc/json')
            .returns('State' => { 'CgroupPath' => '/machine.slice/libpod-gone.scope' })

      stats = MKIt::Container::Podman::Containers.new(client, cgroup_root: @root).stats('abc')

      assert_nil stats.throttled_periods
    end
  end
end
