# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/pod'
require 'mkit/app/model/mkit_job'
require 'mkit/app/model/dns_host'
require_relative '../../db/migrate/010_pod_state'
require_relative '../../db/migrate/012_pod_probe_state'
require_relative '../../db/migrate/015_pod_desired_state'
require_relative '../../db/migrate/016_pod_startup_ok'
require_relative '../../db/migrate/017_pod_creation_error'
require_relative '../../db/migrate/019_pod_draining'
require_relative '../../db/migrate/024_pod_ready_at'

ActiveRecord::Schema.define do
  create_table :pods, force: true do |t|
    t.string :name
    t.string :exit_reason
    t.string :pod_id
    t.string :ip
    t.string :image
    t.string :status
    t.integer :service_id
  end
end
PodState.new.up
PodProbeState.new.up
PodDesiredState.new.up
PodStartupOk.new.up
PodCreationError.new.up
PodDraining.new.up
PodReadyAt.new.up

# live / ready are always part of the pod state, with or without probes
describe Pod do
  let(:pod) { described_class.create!(name: 'web', ip: '10.0.0.5') }
  before { described_class.any_instance.stubs(:service).returns(nil) }

  def info(running:)
    MKIt::Container::Info.new(id: 'abc', name: 'web', running: running)
  end

  describe 'state columns' do
    it 'starts not live, not ready and without restarts' do
      refute pod.live?
      refute pod.ready?
      assert_equal 0, pod.restart_count
      assert_nil pod.started_at
      assert_nil pod.last_exit_code
    end
  end

  describe '#sync_state' do
    it 'notes since when the pod is ready, and keeps it while it is' do
      freeze_time = Time.at(1_000)
      Time.stubs(:now).returns(freeze_time)
      pod.sync_state(info(running: true))
      assert_equal freeze_time, pod.reload.ready_at

      Time.stubs(:now).returns(freeze_time + 60)
      pod.sync_state(info(running: true))
      assert_equal freeze_time, pod.reload.ready_at
    end

    it 'forgets it when the pod stops being ready, and notes the new time when it is again' do
      Time.stubs(:now).returns(Time.at(1_000))
      pod.sync_state(info(running: true))
      pod.sync_state(info(running: false))
      assert_nil pod.reload.ready_at

      Time.stubs(:now).returns(Time.at(2_000))
      pod.sync_state(info(running: true))
      assert_equal Time.at(2_000), pod.reload.ready_at
    end

    it 'is live and ready when the container runs and the pod has an ip' do
      pod.sync_state(info(running: true))
      assert pod.live?
      assert pod.ready?
    end

    it 'is live but not ready while the pod has no ip' do
      pod.update!(ip: nil)
      pod.sync_state(info(running: true))
      assert pod.live?
      refute pod.ready?
    end

    it 'a stopped pod keeps its ip but is neither live nor ready' do
      pod.update!(live: true, ready: true)
      pod.sync_state(info(running: false))
      refute pod.live?
      refute pod.ready?
      assert_equal '10.0.0.5', pod.ip
    end

    it 'is neither live nor ready when the container does not exist' do
      pod.update!(live: true, ready: true)
      pod.sync_state(nil)
      refute pod.live?
      refute pod.ready?
    end

    it 'persists the state' do
      pod.sync_state(info(running: true))
      assert described_class.find(pod.id).ready?
    end

    it 'returns true only when ready changed' do
      assert pod.sync_state(info(running: true))
      refute pod.sync_state(info(running: true))
      assert pod.sync_state(info(running: false))
    end

    it 'does not report a change when only live changed' do
      pod.update!(ip: nil)
      refute pod.sync_state(info(running: true))
      assert pod.live?
    end
  end

  describe '#sync' do
    let(:service) { stub('service', id: 7, pods_network: 'mkit') }

    before do
      described_class.any_instance.stubs(:service).returns(service)
      described_class.any_instance.stubs(:update_dns)
      described_class.any_instance.stubs(:clear_dns)
      MkitJob.stubs(:publish)
    end

    def running(ip)
      MKIt::Container::Info.new(id: 'abc', name: 'web', running: true, addresses: ip ? { 'mkit' => ip } : {})
    end

    it 'takes the ip and the state from the container' do
      pod = described_class.create!(name: 'web')
      pod.sync(running('10.0.0.9'))
      assert_equal '10.0.0.9', pod.ip
      assert pod.ready?
    end

    it 'publishes once when the pod becomes ready' do
      pod = described_class.create!(name: 'web')
      MkitJob.expects(:publish).with(topic: :pod_ip_updated, service_id: 7, pod_id: pod.id).once
      assert pod.sync(running('10.0.0.9'))
    end

    it 'publishes when the pod stops being ready though it keeps its ip' do
      pod = described_class.create!(name: 'web', ip: '10.0.0.9', live: true, ready: true)
      MkitJob.expects(:publish).once
      pod.sync(MKIt::Container::Info.new(id: 'abc', name: 'web', running: false))
      refute pod.ready?
      assert_equal '10.0.0.9', pod.ip
    end

    it 'publishes when the container is gone' do
      pod = described_class.create!(name: 'web', ip: '10.0.0.9', live: true, ready: true)
      MkitJob.expects(:publish).once
      pod.sync(nil)
      assert_nil pod.ip
      refute pod.ready?
    end

    it 'does not publish when nothing changed' do
      pod = described_class.create!(name: 'web', ip: '10.0.0.9', live: true, ready: true)
      MkitJob.expects(:publish).never
      refute pod.sync(running('10.0.0.9'))
    end

    it 'leaves the publishing to the caller with notify: false' do
      pod = described_class.create!(name: 'web')
      MkitJob.expects(:publish).never
      assert pod.sync(running('10.0.0.9'), notify: false)
    end
  end

  describe 'restarts' do
    it '#mark_started sets started_at and does not count the first start as a restart' do
      pod.mark_started
      refute_nil pod.started_at
      assert_equal 0, pod.restart_count
    end

    it '#mark_started counts the next ones as restarts' do
      2.times { pod.mark_started }
      assert_equal 1, pod.restart_count
      pod.mark_started
      assert_equal 2, pod.restart_count
    end

    it '#mark_exited keeps the exit code' do
      pod.mark_exited(137)
      assert_equal 137, described_class.find(pod.id).last_exit_code
    end
  end

  describe '#to_h' do
    before { described_class.any_instance.stubs(:dns_host).returns(nil) }

    it 'describes the state of the pod' do
      pod.update!(image: 'nginx:1.27', live: true, ready: true, restart_count: 2, last_exit_code: 137,
                  started_at: Time.utc(2026, 11, 25, 10, 0, 0))
      h = pod.to_h
      assert_equal true, h['ready']
      assert_equal 2, h['restarts']
      assert_equal 'nginx:1.27', h['image']
      assert_equal 137, h['last_exit_code']
      assert_equal '2026-11-25T10:00:00Z', h['started_at']
      refute_nil h['created_at']
    end

    it 'has no started_at for a pod that never started' do
      assert_nil pod.to_h['started_at']
    end
  end

  describe 'probes' do
    it 'starts with healthy probes and no probe error' do
      assert pod.liveness_ok?
      assert pod.readiness_ok?
      assert_nil pod.last_probe_at
      assert_nil pod.last_probe_error
    end

    it 'a failed liveness makes a running container not live, nor ready' do
      pod.update!(liveness_ok: false)
      pod.sync_state(info(running: true))
      refute pod.live?
      refute pod.ready?
    end

    it 'a failed readiness keeps the pod live but not ready' do
      pod.update!(readiness_ok: false)
      pod.sync_state(info(running: true))
      assert pod.live?
      refute pod.ready?
    end

    it 'a pending startup probe keeps the pod live but not ready, and its phase is STARTING' do
      pod.update!(startup_ok: false, started_at: Time.now)
      pod.sync_state(info(running: true))
      assert pod.live?
      refute pod.ready?
      assert_equal 'STARTING', pod.phase
    end

    it 'the pod is ready once the startup probe passed' do
      pod.update!(startup_ok: false)
      pod.apply_probe(:startup, true)
      pod.sync_state(info(running: true))
      assert pod.ready?
    end

    describe '#apply_probe' do
      it 'keeps the outcome of a probe' do
        pod.apply_probe(:readiness, false, 'http /health answered 503')
        pod.reload
        refute pod.readiness_ok?
        assert_equal 'http /health answered 503', pod.last_probe_error
        refute_nil pod.last_probe_at
      end

      it 'clears the error when the probe recovers' do
        pod.apply_probe(:liveness, false, 'boom')
        pod.apply_probe(:liveness, true)
        assert pod.reload.liveness_ok?
        assert_nil pod.last_probe_error
      end
    end

    describe '#mark_started' do
      def with_readiness_probe(present, startup: false)
        service = stub('service')
        service.stubs(:probe).with(:readiness).returns(present ? Object.new : nil)
        service.stubs(:probe).with(:startup).returns(startup ? Object.new : nil)
        described_class.any_instance.stubs(:service).returns(service)
      end

      it 'resets liveness and clears the last probe error' do
        pod.update!(liveness_ok: false, last_probe_error: 'boom')
        with_readiness_probe(false)
        pod.mark_started
        assert pod.liveness_ok?
        assert_nil pod.last_probe_error
      end

      it 'is not ready until the readiness probe passes when the service has one' do
        with_readiness_probe(true)
        pod.mark_started
        refute pod.readiness_ok?
      end

      it 'is not started until the startup probe passes when the service has one' do
        with_readiness_probe(false, startup: true)
        pod.mark_started
        refute pod.startup_ok?
      end

      it 'is started right away when the service has no startup probe' do
        pod.update!(startup_ok: false)
        with_readiness_probe(false)
        pod.mark_started
        assert pod.startup_ok?
      end

      it 'is ready right away when the service has no readiness probe' do
        pod.update!(readiness_ok: false)
        with_readiness_probe(false)
        pod.mark_started
        assert pod.readiness_ok?
      end
    end
  end

  describe '#restart' do
    let(:containers) { mock('containers') }

    before { MKIt::Container::Registry.stubs(:api).returns(stub(containers: containers)) }

    it 'stops the container and starts it again' do
      seq = sequence('restart')
      containers.expects(:find).with('web').returns(info(running: true)).in_sequence(seq)
      containers.expects(:stop).with('web').in_sequence(seq)
      containers.expects(:find).with('web').returns(info(running: false)).in_sequence(seq)
      containers.expects(:start).with('web').in_sequence(seq)
      pod.restart
    end
  end
end
