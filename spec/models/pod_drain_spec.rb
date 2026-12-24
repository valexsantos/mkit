# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/pod'
require 'mkit/app/model/mkit_job'
require 'mkit/app/model/dns_host'
require 'mkit/termination'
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

ActiveRecord::Schema.define do
  create_table :dns_hosts, force: true do |t|
    t.integer :service_id
    t.integer :pod_id
    t.string :name
    t.string :ip
  end
end

describe Pod do
  let(:policy) { MKIt::Termination::Policy.new(7, 20) }
  let(:service) { stub('service', id: 3, termination: policy, probe: nil, pods_network: 'mkit') }
  let(:pod) { described_class.create!(name: 'web', ip: '10.0.0.5', live: true, ready: true, desired_state: 'running') }
  let(:containers) { mock('containers') }

  before do
    described_class.any_instance.stubs(:service).returns(service)
    described_class.any_instance.stubs(:containers).returns(containers)
  end

  def info(running: true)
    MKIt::Container::Info.new(id: 'abc', name: 'web', running: running)
  end

  describe '#drain' do
    it 'leaves the proxy but stays live, and asks the proxy to be refreshed' do
      MkitJob.expects(:publish).with(topic: :update_proxy_config, service_id: 3)
      pod.drain

      pod.reload
      assert pod.draining
      assert pod.live
      refute pod.ready
    end

    it 'does not make the supervisor bring it back or restart it: it is still wanted running' do
      MkitJob.stubs(:publish)
      pod.drain

      assert pod.reload.wanted_running?
    end
  end

  describe '#sync_state' do
    before { MkitJob.stubs(:publish) }

    it 'does not make a draining pod ready again when its container still runs' do
      pod.drain
      pod.sync_state(info)

      assert pod.live
      refute pod.ready
    end

    it 'serves again once its container is started again' do
      pod.drain
      pod.mark_started
      pod.sync_state(info)

      refute pod.draining
      assert pod.ready
    end
  end

  describe '#undrain' do
    it 'goes back into the proxy (the usual pod_ip_updated refreshes it) when the container still runs' do
      MkitJob.stubs(:publish)
      pod.drain
      containers.stubs(:find).with('web').returns(info)
      MkitJob.expects(:publish).with(topic: :pod_ip_updated, service_id: 3, pod_id: pod.id)
      pod.undrain

      pod.reload
      refute pod.draining
      assert pod.ready
    end
  end

  describe '#undrain when it was not draining' do
    it 'does nothing' do
      MkitJob.expects(:publish).never
      pod.undrain
    end
  end

  describe 'destroying the pod' do
    it 'asks for the container to go, with the time it has to exit' do
      MkitJob.expects(:publish).with(topic: :destroy_pod_saga, service_id: 3, pod_id: pod.id,
                                     data: { pod_name: 'web', termination_grace_seconds: 20 })
      pod.destroy
    end
  end

  describe '#drain_seconds' do
    it 'is the policy of the service' do
      assert_equal 7, pod.drain_seconds
    end
  end

  describe '#halt' do
    it 'gives the container the time its service allows to exit' do
      containers.stubs(:find).returns(info)
      containers.expects(:stop).with('web', timeout: 20)
      pod.halt
    end
  end
end
