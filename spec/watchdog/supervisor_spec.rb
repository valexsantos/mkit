# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/pod'
require 'mkit/app/model/mkit_job'
require 'mkit/app/model/dns_host'
require 'mkit/watchdog/supervisor'
require_relative '../../db/migrate/015_pod_desired_state'
require_relative '../../db/migrate/016_pod_startup_ok'
require_relative '../../db/migrate/017_pod_creation_error'
require_relative '../../db/migrate/019_pod_draining'
require_relative '../../db/migrate/024_pod_ready_at'

ActiveRecord::Schema.define do
  create_table :pods, force: true do |t|
    t.string :name
    t.integer :service_id
    t.boolean :live, default: false, null: false
    t.datetime :started_at
  end
end
PodDesiredState.new.up
PodStartupOk.new.up
PodCreationError.new.up
PodDraining.new.up
PodReadyAt.new.up

describe MKIt::Watchdog::Supervisor do
  let(:t0) { Time.utc(2026, 11, 30, 10, 0, 0) }
  let(:containers) { mock('containers') }
  let(:settings) { MKIt::Watchdog.settings({ 'backoff_base' => 5, 'backoff_max' => 20, 'stable_after' => 60 }) }
  let(:creating) { false }
  let(:services) { [] }
  let(:supervisor) do
    described_class.new(containers: containers, settings: settings, creating: ->(_pod) { creating },
                        services: -> { services })
  end

  def info(running)
    MKIt::Container::Info.new(id: 'abc', name: 'web', running: running)
  end

  def pod(**attrs)
    Pod.create!({ name: 'web', desired_state: 'running' }.merge(attrs))
  end

  before do
    Pod.delete_all
    Pod.any_instance.stubs(:containers).returns(containers)
    containers.stubs(:find).returns(info(false))
  end

  describe 'a pod wanted running whose container is down' do
    it 'starts it right away the first time' do
      pod
      containers.expects(:start).with('web')
      supervisor.tick(t0)
    end

    it 'waits 5, 10, 20 and 20 seconds between the next attempts' do
      record = pod
      containers.expects(:start).times(5)
      waits = 5.times.map do
        now = [record.reload.next_restart_at, t0].compact.max
        supervisor.tick(now)
        record.reload.next_restart_at - now
      end
      assert_equal [5, 10, 20, 20, 20], waits
    end

    it 'does not try before the backoff is over' do
      pod(crash_count: 1, next_restart_at: t0 + 5)
      containers.expects(:start).never
      supervisor.tick(t0 + 4)
    end

    it 'counts the attempt even when starting fails, and goes on with the others' do
      pod
      pod(name: 'api')
      containers.stubs(:find).returns(info(false))
      containers.stubs(:start).with('web').raises(MKIt::Container::Error, 'boom')
      containers.expects(:start).with('api')
      supervisor.tick(t0)
      assert_equal 1, Pod.find_by(name: 'web').crash_count
    end

    it 'stops the tick, with one warning, when the runtime is away: the other pods would fail the same way' do
      pod
      pod(name: 'api')
      containers.expects(:find).once.raises(MKIt::Container::RuntimeDown, 'cannot reach socket')
      MKItLogger.expects(:warn).once.with(regexp_matches(/runtime is away/))
      MKItLogger.expects(:error).never
      supervisor.tick(t0)
    end

    it 'recreates a container that no longer exists' do
      pod
      containers.stubs(:find).returns(nil)
      MkitJob.expects(:publish).with(topic: :create_pod_saga, service_id: nil, data: { pod_name: 'web' })
      supervisor.tick(t0)
    end
  end

  describe 'a pod whose container is still being created' do
    let(:creating) { true }

    it 'does not start (nor count) another creation' do
      record = pod
      containers.stubs(:find).returns(nil)
      MkitJob.expects(:publish).never
      supervisor.tick(t0)
      assert_equal 0, record.reload.crash_count
    end
  end

  # the supervisor works on the pods it listed at the start of the tick; the world moves meanwhile
  describe 'a pod that changes after the supervisor read it' do
    it 'is not started when it was stopped meanwhile' do
      record = pod
      loaded = Pod.find(record.id)
      supervisor = described_class.new(containers: containers, settings: settings, creating: ->(_pod) { false },
                                       pods: -> { [loaded] }, services: -> { [] })
      Pod.where(id: record.id).update_all(desired_state: 'stopped')
      containers.expects(:start).never
      MkitJob.expects(:publish).never
      supervisor.tick(t0)
      assert_equal 0, record.reload.crash_count
    end

    it 'is not recreated when it was destroyed meanwhile' do
      record = pod
      loaded = Pod.find(record.id)
      supervisor = described_class.new(containers: containers, settings: settings, creating: ->(_pod) { false },
                                       pods: -> { [loaded] }, services: -> { [] })
      containers.stubs(:find).returns(nil)
      Pod.where(id: record.id).delete_all
      MkitJob.expects(:publish).never
      supervisor.tick(t0)
    end

    it 'is started once when two supervisors race for the same attempt' do
      record = pod
      supervisors = Array.new(2) do
        loaded = Pod.find(record.id) # both read the pod before either one acted
        described_class.new(containers: containers, settings: settings, creating: ->(_pod) { false },
                            pods: -> { [loaded] }, services: -> { [] })
      end
      containers.expects(:start).with('web').once
      supervisors.each { |supervisor| supervisor.tick(t0) }
      assert_equal 1, record.reload.crash_count
    end
  end

  it 'leaves alone the pods wanted stopped' do
    pod(desired_state: 'stopped')
    containers.expects(:start).never
    supervisor.tick(t0)
  end

  it 'does not touch a running container (e.g. one the liveness probe is restarting)' do
    record = pod(live: false)
    containers.stubs(:find).returns(info(true))
    containers.expects(:start).never
    supervisor.tick(t0)
    assert_equal 0, record.reload.crash_count
  end

  describe 'a pod that runs again' do
    it 'forgets the crashes once it was live for stable_after' do
      record = pod(live: true, started_at: t0, crash_count: 3, next_restart_at: t0 + 20)
      containers.stubs(:find).returns(info(true))
      supervisor.tick(t0 + 59)
      assert_equal 3, record.reload.crash_count
      supervisor.tick(t0 + 60)
      assert_equal 0, record.reload.crash_count
      assert_nil record.next_restart_at
    end
  end

  describe 'the replicas of the services wanted running' do
    let(:first) { stub('service one', id: 1, replicas_off?: true) }
    let(:second) { stub('service two', id: 2, replicas_off?: true) }
    let(:services) { [first, second] }

    before { MkitJob.stubs(:pending?).returns(false) }

    it 'asks for them as a job of the service, which runs in the line of its other jobs' do
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 1)
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 2)
      supervisor.tick(t0)
    end

    it 'does not ask again while the job waits or runs' do
      MkitJob.stubs(:pending?).with(:rollout_next, 1).returns(true)
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 1).never
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 2)
      supervisor.tick(t0)
    end

    it 'asks for nothing when the replicas are complete' do
      first.stubs(:replicas_off?).returns(false)
      second.stubs(:replicas_off?).returns(false)
      MkitJob.expects(:publish).never
      supervisor.tick(t0)
    end

    it 'goes on with the other services when one fails' do
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 1).raises(StandardError, 'boom')
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 2)
      MKItLogger.expects(:error).with(regexp_matches(/boom/))
      supervisor.tick(t0)
    end
  end

  describe 'while the daemon is not ready' do
    it 'does not look at the pods nor start any: a pod that cannot be looked at is not a pod that is down' do
      pod = stub('pod', name: 'web')
      containers.expects(:find).never
      pod.expects(:claim_restart).never
      not_ready = described_class.new(containers: containers, settings: settings, pods: -> { [pod] },
                                      services: -> { [stub('service')] }, ready: -> { false })
      not_ready.tick(t0)
    end
  end
end
