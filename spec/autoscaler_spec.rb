# frozen_string_literal: true

require 'spec_helper'
require 'mkit/hpa/autoscale'
require 'mkit/autoscaler'
require 'mkit/app/model/mkit_job'

describe MKIt::Autoscaler do
  FakeBounds = Struct.new(:min_replicas, :max_replicas) unless defined?(FakeBounds)
  FakeScaled = Struct.new(:id, :name, :autoscale, :resource, :settled, :pods, :last_scaled_at) do
    def settled? = settled

    def active_pods = Array.new(pods) { :pod }
  end

  let(:clock) { [Time.at(10_000)] }
  let(:collector) { stub('collector') }
  let(:services) { [] }
  let(:ready) { [true] }
  let(:autoscaler) do
    described_class.new(collector: collector, services: -> { services }, settings: described_class.settings({}),
                        ready: -> { ready[0] }, clock: -> { clock[0] })
  end

  def web(pods: 2, up: 0, down: 300, settled: true, id: 7, name: 'web')
    FakeScaled.new(id, name, MKIt::HPA::Autoscale.new(70, up, down), FakeBounds.new(1, 10), settled, pods, nil)
  end

  def tick(seconds = 15)
    clock[0] += seconds
    autoscaler.tick
  end

  before { MkitJob.stubs(:pending?).returns(false) }

  it 'asks for the number of pods the policy says, as a job of the autoscaler' do
    services << web
    collector.stubs(:utilization).returns(1.4)
    MkitJob.expects(:publish).with(topic: :scale_service, service_id: 7, data: { replicas: 4, source: 'hpa' })

    tick
  end

  it 'counts the CPU of the pods that were ready before the warm-up' do
    services << web
    collector.expects(:utilization).with('web', ready_since: clock[0] + 15 - 60).returns(nil)
    MkitJob.expects(:publish).never

    tick
  end

  it 'does nothing without a reading, and asks for nothing when the use is where it should be' do
    services << web
    MkitJob.expects(:publish).never
    collector.stubs(:utilization).returns(nil, 0.7)

    tick
    tick
  end

  it 'does nothing while a job that changes the pods of the service waits or runs' do
    services << web
    collector.stubs(:utilization).returns(1.4)
    MkitJob.stubs(:pending?).with(:scale_service, 7).returns(true)
    MkitJob.expects(:publish).never

    tick
  end

  it 'does nothing while the pods are not what the service wants (a rollout, pods being created or retired)' do
    services << web(settled: false)
    collector.expects(:utilization).never
    MkitJob.expects(:publish).never

    tick
  end

  describe 'what it found of each service (#observations)' do
    def found(name = 'web')
      observation = autoscaler.observations.fetch(name)
      [observation.state, observation.recommended]
    end

    before { MkitJob.stubs(:publish) }

    it 'says what the policy found: no reading, steady, scaling up' do
      services << web
      collector.stubs(:utilization).returns(nil, 0.7, 1.4)

      tick
      assert_equal ['no_reading', nil], found
      tick
      assert_equal ['steady', 2], found
      tick
      assert_equal ['scaling_up', 4], found
    end

    it 'says busy while the pods are not what the service wants, or a job is changing them' do
      services << web(settled: false)
      tick
      assert_equal ['busy', nil], found

      services.replace([web])
      collector.stubs(:utilization).returns(1.4)
      MkitJob.stubs(:pending?).with(:rollout_service, 7).returns(true)
      tick
      assert_equal ['busy', nil], found
    end

    it 'says nothing of a service that left, and does not count the ones that were never looked at' do
      services << web << web(id: 8, name: 'api')
      collector.stubs(:utilization).returns(0.7)
      tick
      services.shift
      tick

      assert_equal ['api'], autoscaler.observations.keys
    end

    it 'does not let the one who asks change it' do
      services << web
      collector.stubs(:utilization).returns(0.7)
      tick
      autoscaler.observations.clear

      assert_equal ['web'], autoscaler.observations.keys
    end
  end

  it 'does nothing while the daemon is not ready' do
    services << web
    ready[0] = false
    collector.expects(:utilization).never
    MkitJob.expects(:publish).never

    tick
  end

  it 'starts its windows again for a service that was left out for a while (the autoscaler was off)' do
    services << web(up: 30)
    collector.stubs(:utilization).returns(1.4)
    MkitJob.expects(:publish).never

    tick(0)
    tick(15)
    left = services.shift
    tick(15)
    services << left
    tick(15) # without the break it would be 45 s since the first one: a whole window
  end

  it 'goes on with the other services when one fails' do
    services << web(name: 'broken', id: 1) << web(name: 'web', id: 7)
    collector.stubs(:utilization).with('broken', anything).raises(StandardError, 'boom')
    collector.stubs(:utilization).with('web', anything).returns(1.4)
    MkitJob.expects(:publish).with(topic: :scale_service, service_id: 7, data: { replicas: 4, source: 'hpa' })

    tick
  end

  it 'passes the time of the last change to the policy: no scale down before a window has gone by' do
    scaled = web(pods: 6, up: 0, down: 0)
    scaled.last_scaled_at = clock[0] + 15 # as if it had just changed
    services << scaled
    collector.stubs(:utilization).returns(0.1)
    MkitJob.expects(:publish).never

    tick(0)
  end

  it 'has a loop of its own, at the interval it was configured with' do
    assert_equal 'autoscaler', autoscaler.ticker.name
    assert_equal 15, autoscaler.ticker.interval
  end
end
