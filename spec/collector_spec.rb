# frozen_string_literal: true

require 'spec_helper'
require 'mkit/collector'

describe MKIt::Collector do
  Resource = Struct.new(:cpu_limits, :cpu_requests, :memory_limits, :memory_requests, :min_replicas, :max_replicas)
  CollectedPod = Struct.new(:name, :pod_id, :live, :ready_at) do
    def live? = live
  end
  CollectedService = Struct.new(:name, :pod, :resource)

  # asks nothing of a runtime: what it is told each container uses (nil: the container is gone, an exception: the
  # runtime did not answer)
  class FakeContainers
    attr_accessor :delay

    def initialize
      @stats = {}
    end

    def uses(container, cpu_seconds: 1.0, memory_bytes: 100, **throttling)
      @stats[container] = MKIt::Container::Stats.new(cpu_seconds: cpu_seconds, memory_bytes: memory_bytes, **throttling)
    end

    def breaks(container, error)
      @stats[container] = error
    end

    def gone(container)
      @stats.delete(container)
    end

    def stats(container)
      sleep(delay) if delay
      answer = @stats[container]
      raise answer if answer.is_a?(Exception)

      answer
    end
  end

  let(:now) { [0.0] }
  let(:containers) { FakeContainers.new }
  let(:services) { [] }
  let(:section) { {} }
  let(:collector) do
    MKIt::Collector.new(containers: containers, services: -> { services }, settings: MKIt::Collector.settings(section),
                        clock: -> { now[0] }, timeout: 0.5)
  end

  def pod(name, container, live: true, ready_at: nil)
    CollectedPod.new(name, container, live, ready_at)
  end

  def service(name, pods, resource: Resource.new)
    CollectedService.new(name, pods, resource)
  end

  def tick(seconds = 15)
    now[0] += seconds
    collector.collect
  end

  def reading(pod_name)
    collector.readings.find { |r| r.pod == pod_name }
  end

  describe 'the CPU rate of a pod' do
    before { services << service('web', [pod('web-1', 'c1')]) }

    it 'is the CPU it used between two readings over the seconds between them' do
      containers.uses('c1', cpu_seconds: 2.0)
      tick(0)
      containers.uses('c1', cpu_seconds: 3.5)
      tick(15)

      assert_in_delta 0.1, reading('web-1').cpu_cores, 1e-9
    end

    it 'is not said with a single reading' do
      containers.uses('c1')
      tick(0)

      assert_nil reading('web-1').cpu_cores
    end

    it 'starts over for a pod whose container is another one now (it was restarted)' do
      containers.uses('c1', cpu_seconds: 50.0)
      tick(0)
      services.first.pod = [pod('web-1', 'c2')]
      containers.uses('c2', cpu_seconds: 0.2)
      tick(15)

      assert_nil reading('web-1').cpu_cores
    end

    it 'is never negative: a counter that went down starts over' do
      containers.uses('c1', cpu_seconds: 9.0)
      tick(0)
      containers.uses('c1', cpu_seconds: 1.0)
      tick(15)

      assert_nil reading('web-1').cpu_cores
    end

    it 'is never negative, even with a reading that has no CPU between a high counter and a low one' do
      containers.uses('c1', cpu_seconds: 10.0)
      tick(0)
      containers.uses('c1', cpu_seconds: nil, memory_bytes: 5)
      tick(15)
      containers.uses('c1', cpu_seconds: 2.0)
      tick(15)

      assert_nil reading('web-1').cpu_cores
    end

    it 'only looks at the last rate_window seconds' do
      containers.uses('c1', cpu_seconds: 0.0)
      tick(0)
      # 0.1 cores for two minutes, then 0.5 cores for the last minute
      (1..8).each { |step| containers.uses('c1', cpu_seconds: step * 15 * 0.1) && tick(15) }
      (1..4).each { |step| containers.uses('c1', cpu_seconds: 12.0 + (step * 15 * 0.5)) && tick(15) }

      assert_in_delta 0.5, reading('web-1').cpu_cores, 1e-9
    end
  end

  describe 'what a tick reads' do
    it 'reads the other pods when the runtime has no stats for one of them (it is gone) or fails on it' do
      services << service('web', [pod('web-1', 'c1'), pod('web-2', 'c2'), pod('web-3', 'c3')])
      containers.gone('c1')
      containers.breaks('c2', MKIt::Container::Error.new('runtime down'))
      containers.uses('c3', memory_bytes: 7)
      tick(0)

      assert_equal %w[web-3], collector.readings.map(&:pod)
      assert_equal 7, reading('web-3').memory_bytes
    end

    it 'does not ask for a pod that is not live or has no container yet' do
      services << service('web', [pod('web-1', 'c1', live: false), pod('web-2', nil)])
      tick(0)

      assert_empty collector.readings
    end

    it 'forgets a pod that is no longer live' do
      services << service('web', [pod('web-1', 'c1')])
      containers.uses('c1')
      tick(0)
      services.first.pod = [pod('web-1', 'c1', live: false)]
      tick(15)

      assert_empty collector.readings
    end

    it 'waits the timeout at most for a runtime that does not answer' do
      services << service('web', [pod('web-1', 'c1')])
      containers.uses('c1')
      containers.delay = 5
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      tick(0)

      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
      assert_empty collector.readings
    end

    it 'says the throttling when the runtime gave it' do
      services << service('web', [pod('web-1', 'c1')])
      containers.uses('c1', periods: 82, throttled_periods: 81, throttled_seconds: 1.5)
      tick(0)

      r = reading('web-1')

      assert_equal [82, 81, 1.5], [r.periods, r.throttled_periods, r.throttled_seconds]
    end
  end

  describe 'how old the readings are' do
    before do
      services << service('web', [pod('web-1', 'c1')])
      containers.uses('c1')
    end

    it 'has no age before the first tick, and readings of none' do
      assert_nil collector.age
      assert_empty collector.readings
    end

    it 'says the seconds since the last tick that read' do
      tick(0)
      now[0] += 10

      assert_in_delta 10, collector.age, 1e-9
      assert_equal 1, collector.readings.size
    end

    it 'does not say what is older than three intervals (it would pass for current)' do
      tick(0)
      now[0] += 46

      assert_empty collector.readings
      assert_in_delta 46, collector.age, 1e-9
    end

    it 'keeps ageing while the runtime answers for nobody' do
      tick(0)
      containers.breaks('c1', MKIt::Container::Error.new('down'))
      tick(15)
      tick(15)

      assert_in_delta 30, collector.age, 1e-9
    end
  end

  describe 'the resources of a pod' do
    it 'are the cores and bytes of the requests and limits of its service' do
      resource = Resource.new('500m', '250m', '1Gi', '256Mi', 1, 3)
      services << service('web', [pod('web-1', 'c1')], resource: resource)
      containers.uses('c1')
      tick(0)
      r = reading('web-1')

      assert_equal [0.25, 0.5, 256 * 1024 * 1024, 1024 * 1024 * 1024],
                   [r.cpu_request_cores, r.cpu_limit_cores, r.memory_request_bytes, r.memory_limit_bytes]
    end

    it 'say nothing for what the service does not have, and 0m, 0Mi is no limit' do
      services << service('web', [pod('web-1', 'c1')], resource: Resource.new('0m', nil, '0Mi', nil, 1, 1))
      containers.uses('c1')
      tick(0)
      r = reading('web-1')

      assert_equal [nil, nil, nil, nil], [r.cpu_request_cores, r.cpu_limit_cores, r.memory_request_bytes, r.memory_limit_bytes]
    end
  end

  describe 'the CPU utilization of a service' do
    def two_pods(requests)
      services << service('web', [pod('web-1', 'c1'), pod('web-2', 'c2')], resource: Resource.new(nil, requests, nil, nil, 1, 3))
      containers.uses('c1', cpu_seconds: 0.0)
      containers.uses('c2', cpu_seconds: 0.0)
      tick(0)
      containers.uses('c1', cpu_seconds: 3.0) # 0.2 cores
      containers.uses('c2', cpu_seconds: 6.0) # 0.4 cores
      tick(15)
    end

    it 'is the CPU in use of its pods over what they requested' do
      two_pods('500m')

      assert_in_delta 0.6, collector.utilization('web'), 1e-9
    end

    it 'is nil for a service that requested nothing (a percentage of nothing)' do
      two_pods(nil)

      assert_nil collector.utilization('web')
    end

    it 'is nil for a service that is not there' do
      two_pods('500m')

      assert_nil collector.utilization('other')
    end

    it 'leaves out the pods that have no rate yet (just started)' do
      two_pods('500m')
      services.first.pod << pod('web-3', 'c3')
      containers.uses('c3', cpu_seconds: 100.0)
      containers.uses('c1', cpu_seconds: 6.0) # still 0.2 cores
      containers.uses('c2', cpu_seconds: 12.0) # still 0.4 cores
      tick(15)

      assert_in_delta 0.6, collector.utilization('web'), 1e-9
    end
  end

  describe 'the CPU utilization of the pods that are ready since a time' do
    let(:long_ago) { Time.at(1_000) }
    let(:just_now) { Time.at(1_090) }
    let(:since) { Time.at(1_030) } # what the autoscaler passes: now minus the warm-up

    def pods_and_rates(ready_a, ready_b)
      services << service('web', [pod('web-1', 'c1', ready_at: ready_a), pod('web-2', 'c2', ready_at: ready_b)],
                          resource: Resource.new(nil, '500m', nil, nil, 1, 3))
      containers.uses('c1', cpu_seconds: 0.0)
      containers.uses('c2', cpu_seconds: 0.0)
      tick(0)
      containers.uses('c1', cpu_seconds: 3.0) # 0.2 cores
      containers.uses('c2', cpu_seconds: 6.0) # 0.4 cores
      tick(15)
    end

    it 'counts the pods that were ready by then, and leaves out the ones that became ready after' do
      pods_and_rates(long_ago, just_now)

      assert_in_delta 0.4, collector.utilization('web', ready_since: since), 1e-9 # 0.2 over 0.5
    end

    it 'leaves out a pod that is not ready' do
      pods_and_rates(long_ago, nil)

      assert_in_delta 0.4, collector.utilization('web', ready_since: since), 1e-9
    end

    it 'is nil when none was ready by then' do
      pods_and_rates(just_now, nil)

      assert_nil collector.utilization('web', ready_since: since)
    end

    it 'counts every pod with a rate when it is not asked for the warm-up' do
      pods_and_rates(just_now, nil)

      assert_in_delta 0.6, collector.utilization('web'), 1e-9
    end
  end
end
