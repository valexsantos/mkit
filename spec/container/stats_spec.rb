# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/docker/containers'
require 'mkit/container/podman/containers'
require 'mkit/container/podman/mapper'

# What a container uses now: the payloads are the ones the real daemons answered (spec/fixtures, make capture-fixtures)
{ 'docker' => [MKIt::Container::Docker::Containers, DockerFixtures],
  'podman' => [MKIt::Container::Podman::Containers, PodmanFixtures] }.each do |runtime, (klass, fixtures)|
  describe "#{runtime} containers stats" do
    let(:client) { mock('client') }
    let(:containers) { klass.new(client) }
    let(:payload) { fixtures.listing('container_stats') }

    # Podman also asks libpod where the cgroup of the container is (for its throttling, see cgroup_spec): none here
    before { client.stubs(:get).with(regexp_matches(%r{/libpod/containers/})).returns(nil) if runtime == 'podman' }

    def asks_for_the_stats_of(id)
      client.expects(:get).with("/containers/#{id}/stats", { stream: false, 'one-shot': true })
    end

    it 'asks for one reading, without waiting for the second one of a stream' do
      asks_for_the_stats_of('abc').returns(payload)

      containers.stats('abc')
    end

    it 'has the CPU the container used, in seconds (the runtime counts nanoseconds)' do
      asks_for_the_stats_of('abc').returns(payload)

      assert_in_delta payload.dig('cpu_stats', 'cpu_usage', 'total_usage') / 1e9, containers.stats('abc').cpu_seconds, 1e-9
    end

    it 'has the memory the container holds, without the cache the kernel can take back' do
      asks_for_the_stats_of('abc').returns(payload)
      memory = payload['memory_stats']
      cache = memory.dig('stats', 'inactive_file') || memory.dig('stats', 'total_inactive_file') || 0

      assert_equal memory['usage'] - cache, containers.stats('abc').memory_bytes
    end

    it 'is nil when the container is gone' do
      asks_for_the_stats_of('gone').returns(nil)

      assert_nil containers.stats('gone')
    end
  end
end

describe MKIt::Container::Docker::Mapper do
  describe '.stats' do
    def stats(memory)
      described_class.stats('cpu_stats' => { 'cpu_usage' => { 'total_usage' => 2_500_000_000 } }, 'memory_stats' => memory)
    end

    it 'takes the inactive file cache of cgroup v2 off the usage' do
      assert_equal 700, stats('usage' => 1000, 'stats' => { 'inactive_file' => 300 }).memory_bytes
    end

    it 'takes the one of cgroup v1 off the usage' do
      assert_equal 700, stats('usage' => 1000, 'stats' => { 'total_inactive_file' => 300 }).memory_bytes
    end

    it 'is the usage when the runtime does not say what the cache is (Podman)' do
      assert_equal 1000, stats('usage' => 1000, 'stats' => {}).memory_bytes
      assert_equal 1000, stats('usage' => 1000).memory_bytes
    end

    it 'does not go below zero when the cache is more than the usage' do
      assert_equal 0, stats('usage' => 100, 'stats' => { 'inactive_file' => 300 }).memory_bytes
    end

    it 'has the CPU in seconds' do
      assert_in_delta 2.5, stats('usage' => 1).cpu_seconds, 1e-9
    end

    def with_throttling(data)
      { 'cpu_stats' => { 'cpu_usage' => { 'total_usage' => 1 }, 'throttling_data' => data } }
    end

    it 'has the throttling the daemon counted, the time held back in seconds (Docker fills it)' do
      reading = described_class.stats(with_throttling('periods' => 85, 'throttled_periods' => 84, 'throttled_time' => 5_734_010_000))

      assert_equal [85, 84, 5.73401], [reading.periods, reading.throttled_periods, reading.throttled_seconds]
    end

    it 'has none for a container with no CPU quota (no periods)' do
      reading = described_class.stats(with_throttling('periods' => 0, 'throttled_periods' => 0, 'throttled_time' => 0))

      assert_equal [nil, nil, nil], [reading.periods, reading.throttled_periods, reading.throttled_seconds]
    end

    it 'leaves out what the runtime did not say (nil, not zero)' do
      reading = described_class.stats({})

      assert_nil reading.cpu_seconds
      assert_nil reading.memory_bytes
    end
  end
end

describe MKIt::Container::Podman::Mapper do
  it 'does not take the throttling of the API: Podman says zero for it, with or without a quota' do
    payload = { 'cpu_stats' => { 'cpu_usage' => { 'total_usage' => 1 },
                                 'throttling_data' => { 'periods' => 85, 'throttled_periods' => 84, 'throttled_time' => 5_734_010_000 } } }
    reading = described_class.stats(payload)

    assert_equal [nil, nil, nil], [reading.periods, reading.throttled_periods, reading.throttled_seconds]
  end
end
