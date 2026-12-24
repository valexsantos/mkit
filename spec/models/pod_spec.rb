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
    t.string :image
    t.string :ip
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

ActiveRecord::Schema.define do
  create_table :dns_hosts, force: true do |t|
    t.integer :service_id
    t.integer :pod_id
    t.string :name
    t.string :ip
  end
end

describe Pod do
  let(:containers) { mock('containers') }
  let(:pod) { described_class.new(name: 'web', ip: '10.0.0.5') }

  before { MKIt::Container::Registry.stubs(:api).returns(stub(containers: containers)) }

  def info(running:, addresses: {})
    MKIt::Container::Info.new(id: 'abc', name: 'web', running: running, addresses: addresses)
  end

  describe '#set_status_from_container' do
    it 'is PENDING when the container does not exist' do
      containers.stubs(:find).with('web').returns(nil)
      assert_equal MKIt::Status::PENDING, pod.set_status_from_container
    end

    it 'is RUNNING when the container runs' do
      containers.stubs(:find).returns(info(running: true))
      assert_equal MKIt::Status::RUNNING, pod.set_status_from_container
    end

    it 'is STOPPED when the container exists but is not running' do
      containers.stubs(:find).returns(info(running: false))
      assert_equal MKIt::Status::STOPPED, pod.set_status_from_container
    end

    it 'persists the status' do
      containers.stubs(:find).returns(info(running: true))
      pod.set_status_from_container
      assert_equal MKIt::Status::RUNNING, described_class.find(pod.id).status
    end
  end

  describe '#start' do
    it 'starts a stopped container' do
      containers.stubs(:find).returns(info(running: false))
      containers.expects(:start).with('web')
      pod.start
    end

    it 'wants the pod running, even when the start fails' do
      pod.save!
      containers.stubs(:find).returns(info(running: false))
      containers.stubs(:start).raises(MKIt::Container::Error, 'boom')
      assert_raises(MKIt::Container::Error) { pod.start }
      assert_equal 'running', described_class.find(pod.id).desired_state
    end

    it 'does not start a running container' do
      containers.stubs(:find).returns(info(running: true))
      containers.expects(:start).never
      pod.start
    end

    it 'recreates the container when it does not exist (removed from outside)' do
      containers.stubs(:find).returns(nil)
      containers.expects(:start).never
      MkitJob.expects(:publish).with(topic: :create_pod_saga, service_id: pod.service_id, data: { pod_name: 'web' })
      pod.start
    end

    it 'does not recreate a container that exists, running or not' do
      containers.stubs(:find).returns(info(running: false), info(running: true))
      containers.stubs(:start)
      MkitJob.expects(:publish).never
      2.times { pod.start }
    end
  end

  describe '#stop' do
    it 'stops a running container' do
      containers.stubs(:find).returns(info(running: true))
      containers.expects(:stop).with('web')
      pod.stop
    end

    it 'wants the pod stopped' do
      pod.update!(desired_state: 'running')
      containers.stubs(:find).returns(info(running: true))
      containers.stubs(:stop)
      pod.stop
      assert_equal 'stopped', described_class.find(pod.id).desired_state
    end

    it 'does nothing when the container is stopped or missing' do
      containers.stubs(:find).returns(info(running: false)).then.returns(nil)
      containers.expects(:stop).never
      pod.stop
      pod.stop
    end
  end

  describe '#halt' do
    it 'stops the container but keeps the pod wanted running' do
      pod.update!(desired_state: 'running')
      containers.stubs(:find).returns(info(running: true))
      containers.expects(:stop).with('web')
      pod.halt
      assert_equal 'running', described_class.find(pod.id).desired_state
    end
  end

  describe '#restart' do
    it 'keeps the pod wanted running while the container is down' do
      pod.update!(desired_state: 'running')
      containers.stubs(:find).returns(info(running: true), info(running: false))
      containers.stubs(:stop)
      containers.stubs(:start)
      pod.restart
      assert_equal 'running', described_class.find(pod.id).desired_state
    end
  end

  describe '#phase' do
    it 'is CREATING until the pod ran for the first time' do
      pod.desired_state = 'running'
      assert_equal 'CREATING', pod.phase
    end

    it 'is RUNNING while live' do
      pod.assign_attributes(live: true, started_at: Time.now)
      assert_equal 'RUNNING', pod.phase
    end

    it 'is RESTARTING when it ran, should run and is down' do
      pod.assign_attributes(desired_state: 'running', started_at: Time.now)
      assert_equal 'RESTARTING', pod.phase
    end

    it 'is STOPPED when it ran and was stopped on purpose' do
      pod.assign_attributes(desired_state: 'stopped', started_at: Time.now)
      assert_equal 'STOPPED', pod.phase
    end
  end

  describe 'a creation that failed' do
    it 'is FAILED, with the cause, until the pod runs' do
      pod.assign_attributes(creation_error: 'image not found')
      assert_equal 'FAILED', pod.phase
      assert_equal 'image not found', pod.to_h['creation_error']
    end

    it 'is not FAILED once it ran' do
      pod.assign_attributes(creation_error: 'old', started_at: Time.now, desired_state: 'stopped')
      assert_equal 'STOPPED', pod.phase
    end

    it 'forgets the cause when the container starts' do
      pod.save!
      pod.update!(creation_error: 'image not found')
      pod.stubs(:service).returns(nil)
      pod.mark_started
      assert_nil pod.reload.creation_error
    end
  end

  describe '#to_h' do
    it 'shows the phase, and the next attempt while restarting' do
      pod.assign_attributes(desired_state: 'running', started_at: Time.now, crash_count: 2,
                            next_restart_at: Time.utc(2026, 11, 30, 10, 0, 5))
      assert_equal 'RESTARTING', pod.to_h['status']
      assert_equal '2026-11-30T10:00:05Z', pod.to_h['next_restart_at']
    end

    it 'has no next attempt when it is not restarting' do
      pod.assign_attributes(desired_state: 'stopped', started_at: Time.now, crash_count: 2)
      assert_equal 'STOPPED', pod.to_h['status']
      assert_nil pod.to_h['next_restart_at']
    end
  end

  describe '#clean_up' do
    it 'wants the pod stopped before the container is removed' do
      pod.save!
      pod.update!(desired_state: 'running')
      pod.stubs(:service).returns(stub(id: 1, termination: nil))
      MkitJob.stubs(:publish)
      pod.clean_up
      assert_equal 'stopped', described_class.find(pod.id).desired_state
    end
  end

  describe '#restart_loop?' do
    it 'is not a loop below the threshold' do
      pod.assign_attributes(desired_state: 'running', crash_count: 2)
      refute pod.restart_loop?
    end

    it 'is a loop when it crashed 3 times and is wanted running' do
      pod.assign_attributes(desired_state: 'running', crash_count: 3)
      assert pod.restart_loop?
    end

    it 'is not a loop when the pod is not wanted running' do
      pod.assign_attributes(desired_state: 'stopped', crash_count: 5)
      refute pod.restart_loop?
    end
  end

  describe '#kill!' do
    before do
      pod.save!
      pod.update!(desired_state: 'running')
      pod.stubs(:service).returns(stub(id: 1, termination: stub(termination_grace_seconds: 30)))
    end

    it 'destroys the pod and its container goes with no time to exit' do
      MkitJob.expects(:publish).with(has_entries(topic: :destroy_pod_saga, pod_id: pod.id,
                                                 data: has_entries(termination_grace_seconds: 0)))
      pod.kill!
      assert_nil described_class.find_by(id: pod.id)
    end

    it 'wants the pod stopped first, so the supervisor leaves it alone' do
      MkitJob.stubs(:publish)
      pod.expects(:want).with('stopped')
      pod.kill!
    end

    it 'leaves the time to exit of a pod that is destroyed the usual way' do
      assert_equal({ termination_grace_seconds: 30 }, pod.termination_data)
    end
  end

  describe '#sync_ip' do
    let(:pod) { described_class.create!(name: 'web', ip: '10.0.0.5') }

    before do
      pod.stubs(:service).returns(stub(pods_network: 'mkit', id: 7, name: 'svc'))
      pod.stubs(:update_dns)
    end

    it 'keeps the ip and publishes nothing when it did not change' do
      MkitJob.expects(:publish).never
      pod.expects(:update_dns).never
      assert_equal '10.0.0.5', pod.sync_ip(info(running: true, addresses: { 'mkit' => '10.0.0.5' }))
    end

    it 'saves the new ip and its dns, then publishes pod_ip_updated' do
      sequence = sequence('ip update')
      pod.expects(:update_dns).in_sequence(sequence)
      MkitJob.expects(:publish).with(topic: :pod_ip_updated, service_id: 7, pod_id: pod.id).in_sequence(sequence)
      assert_equal '10.0.0.9', pod.sync_ip(info(running: true, addresses: { 'mkit' => '10.0.0.9' }))
      assert_equal '10.0.0.9', described_class.find(pod.id).ip # already persisted when the job is published
    end

    it 'sets the first ip of a new pod' do
      pod.update!(ip: nil)
      MkitJob.expects(:publish)
      assert_equal '10.0.0.5', pod.sync_ip(info(running: true, addresses: { 'mkit' => '10.0.0.5' }))
    end

    it 'keeps the last ip while the container exists without one (stopped or not started)' do
      MkitJob.expects(:publish).never
      assert_equal '10.0.0.5', pod.sync_ip(info(running: false, addresses: { 'mkit' => '' }))
      assert_equal '10.0.0.5', pod.sync_ip(info(running: false, addresses: { 'other' => '1.1.1.1' }))
      assert_equal '10.0.0.5', pod.ip
    end

    describe 'when the container no longer exists' do
      it 'clears the ip, drops the dns record and publishes pod_ip_updated' do
        DnsHost.create!(pod_id: pod.id, name: 'svc.internal', ip: '10.0.0.5')
        MkitJob.expects(:publish).with(topic: :pod_ip_updated, service_id: 7, pod_id: pod.id)
        assert_nil pod.sync_ip(nil)
        assert_nil described_class.find(pod.id).ip
        assert_equal 0, DnsHost.where(pod_id: pod.id).count
      end

      it 'publishes nothing when the pod had no ip already' do
        pod.update!(ip: nil)
        MkitJob.expects(:publish).never
        assert_nil pod.sync_ip(nil)
      end
    end

    it 'does not publish when notify is false, the caller does it' do
      MkitJob.expects(:publish).never
      pod.sync_ip(info(running: true, addresses: { 'mkit' => '10.0.0.9' }), notify: false)
      assert pod.saved_change_to_ip?
      assert_equal '10.0.0.9', described_class.find(pod.id).ip
    end

    it 'does not wait for the ip' do
      pod.expects(:sleep).never
      pod.sync_ip(info(running: false))
    end
  end
end
