# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require 'mkit/app/model/mkit_job'
require 'mkit/app/model/workflow_run'
require_relative '../../db/migrate/013_create_workflow_runs'
require_relative '../../db/migrate/014_workflow_run_attempts'
require_relative '../../db/migrate/015_pod_desired_state'
require_relative '../../db/migrate/016_pod_startup_ok'
require_relative '../../db/migrate/017_pod_creation_error'
require_relative '../../db/migrate/018_service_termination'
require_relative '../../db/migrate/019_pod_draining'
require_relative '../../db/migrate/020_service_desired_state'
require_relative '../../db/migrate/022_service_autoscale'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.string :image
    t.string :pods_network
    t.integer :version
  end
  create_table :pods, force: true do |t|
    t.string :name
    t.string :pod_id
    t.string :ip
    t.string :image
    t.string :status
    t.integer :service_id
    t.integer :version
    t.boolean :live, default: false, null: false
    t.boolean :ready, default: false, null: false
  end
  create_table :dns_hosts, force: true do |t|
    t.integer :pod_id
    t.integer :service_id
    t.string :name
    t.string :ip
  end
end
CreateWorkflowRuns.new.up
WorkflowRunAttempts.new.up
PodDesiredState.new.up
PodStartupOk.new.up
PodCreationError.new.up
PodDraining.new.up
ServiceTermination.new.up
ServiceDesiredState.new.up
ServiceAutoscale.new.up
WorkflowRun.reset_column_information
Service.reset_column_information

# the pod of a service is found by its name or id, and the replicas that are missing are told
describe Service do
  let(:service) { described_class.create!(name: 'web', version: 2) }

  before do
    WorkflowRun.delete_all
    Pod.delete_all
    Service.delete_all
    service.stubs(:resource).returns(stub(min_replicas: 2))
    MkitJob.stubs(:leaving_pod_ids).returns([])
  end

  def add_pod(name, version: 2, **attrs)
    service.pod.create!({ name: name, version: version }.merge(attrs))
  end

  describe '#find_pod_by_id_or_name' do
    it 'finds a pod by its name, even when the name starts with the id of another pod' do
      other = add_pod('aaaaaaaaaaaa', id: 42)
      wanted = add_pod('42f0ab12cd34')

      assert_equal wanted, service.find_pod_by_id_or_name('42f0ab12cd34')
      refute_equal other, service.find_pod_by_id_or_name('42f0ab12cd34')
    end

    it 'finds a pod by its id' do
      pod = add_pod('aaaaaaaaaaaa', id: 42)

      assert_equal pod, service.find_pod_by_id_or_name('42')
    end

    it 'finds nothing for an unknown name, and nothing of another service' do
      add_pod('aaaaaaaaaaaa')
      Pod.create!(name: 'bbbbbbbbbbbb', service_id: service.id + 1, version: 2)

      assert_nil service.find_pod_by_id_or_name('nope')
      assert_nil service.find_pod_by_id_or_name('bbbbbbbbbbbb')
    end
  end

  def leaving(pod, workflow: 'replace_pod', status: WorkflowRun::RUNNING)
    run = WorkflowRun.new(name: workflow, service_id: service.id, status: status)
    run.context = { 'old_pod_id' => pod.id }
    run.save!
  end

  describe '#replicas' do
    it 'is the min when there is no desired' do
      assert_equal 2, service.replicas
    end

    it 'is the desired when it is set, and the pods missing are counted against it' do
      service.update_column(:desired_replicas, 4)
      add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')

      assert_equal 4, service.replicas
      assert_equal 2, service.missing_pods
    end

    it 'counts the pods in excess above the desired, not above the min' do
      service.update_column(:desired_replicas, 1)
      3.times { |i| add_pod("pod#{i}") }

      assert_equal 2, service.excess_pods
    end
  end

  describe '#replicas_off?' do
    it 'is true when there are fewer pods than min_replicas and none of an older version' do
      add_pod('aaaaaaaaaaaa')

      assert service.replicas_off?
    end

    it 'is true when there are more pods than min_replicas' do
      3.times { |i| add_pod("pod#{i}") }

      assert service.replicas_off?
    end

    it 'is false when the replicas are complete' do
      add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')

      refute service.replicas_off?
    end

    it 'is false while a pod of an older version is left: the rollout takes care of it' do
      add_pod('aaaaaaaaaaaa', version: 1)

      refute service.replicas_off?
    end

    it 'is false for a service that is not wanted running' do
      service.update_column(:desired_state, 'stopped')
      add_pod('aaaaaaaaaaaa')

      refute service.replicas_off?
    end

    it 'does not count the pod a replacement is taking out (the new one is already there)' do
      old = add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')
      add_pod('cccccccccccc')
      leaving(old)

      refute service.replicas_off?
    end

    it 'does not count the pod whose replacement or retirement is still a job that waits (the workflow has not started)' do
      old = add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')
      add_pod('cccccccccccc')
      MkitJob.stubs(:leaving_pod_ids).with(service.id).returns([old.id])

      refute service.replicas_off?
    end

    it 'does not count the pod that is being retired' do
      pods = 3.times.map { |i| add_pod("pod#{i}") }
      leaving(pods.first, workflow: 'retire_pod')

      refute service.replicas_off?
    end

    it 'counts a pod whose replacement or retirement is over' do
      pods = 3.times.map { |i| add_pod("pod#{i}") }
      leaving(pods.first, workflow: 'retire_pod', status: WorkflowRun::COMPENSATED)

      assert service.replicas_off?
    end
  end

  describe '#rollout_next retiring the excess' do
    before do
      MkitJob.stubs(:publish)
      MkitJob.stubs(:pending?).returns(false)
    end

    it 'retires the pod that is not ready first' do
      add_pod('aaaaaaaaaaaa', ready: true)
      odd = add_pod('bbbbbbbbbbbb', ready: false)
      add_pod('cccccccccccc', ready: true)

      MkitJob.expects(:publish).with(topic: :retire_pod_saga, service_id: service.id, data: { old_pod_id: odd.id })
      service.rollout_next
    end

    it 'retires the newest pod when all are ready' do
      add_pod('aaaaaaaaaaaa', ready: true)
      add_pod('bbbbbbbbbbbb', ready: true)
      newest = add_pod('cccccccccccc', ready: true)

      MkitJob.expects(:publish).with(topic: :retire_pod_saga, service_id: service.id, data: { old_pod_id: newest.id })
      service.rollout_next
    end

    it 'retires one at a time: not while a retirement runs' do
      pods = 4.times.map { |i| add_pod("pod#{i}", ready: true) }
      leaving(pods.first, workflow: 'retire_pod')

      MkitJob.expects(:publish).never
      service.rollout_next
    end

    it 'does not ask twice while the job that starts the retirement waits' do
      3.times { |i| add_pod("pod#{i}", ready: true) }
      MkitJob.stubs(:pending?).with(:retire_pod_saga, service.id).returns(true)

      MkitJob.expects(:publish).never
      service.rollout_next
    end

    it 'does nothing when the replicas are as wanted' do
      2.times { |i| add_pod("pod#{i}", ready: true) }

      MkitJob.expects(:publish).never
      service.rollout_next
    end

    it 'creates the pods that are missing' do
      add_pod('aaaaaaaaaaaa')

      service.expects(:spawn_pods).with(1)
      service.rollout_next
    end
  end

  describe '#scale!' do
    it 'only saves the number: the supervisor settles the replicas, with no new version' do
      resource = mock('resource')
      service.stubs(:resource).returns(resource)
      resource.expects(:scale).with(3, nil)
      service.expects(:rollout_next).never
      service.expects(:spawn_pods).never
      MkitJob.expects(:publish).never

      service.scale!(3)
      assert_equal 2, service.reload.version
    end

    it 'saves the max with it when it is given' do
      resource = mock('resource')
      service.stubs(:resource).returns(resource)
      resource.expects(:scale).with(2, 6)

      service.scale!(2, 6)
    end

    it 'is what makes the replicas off, for the supervisor to find' do
      add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')
      resource = Struct.new(:min_replicas) { def scale(n, _max = nil) = self.min_replicas = n }.new(2)
      service.stubs(:resource).returns(resource)
      refute service.replicas_off?

      service.scale!(3)
      assert service.replicas_off?
      service.scale!(1)
      assert service.replicas_off?
    end
  end

  describe '#remove_pod' do
    let(:pod) { add_pod('aaaaaaaaaaaa') }

    it 'replaces the pod (the new one first) when it is graceful and the service runs' do
      service.expects(:replace_pod).with(pod)
      pod.expects(:kill!).never

      service.remove_pod(pod, graceful: true)
    end

    it 'kills it now when it is not graceful' do
      service.expects(:replace_pod).never
      pod.expects(:kill!)

      service.remove_pod(pod, graceful: false)
    end

    it 'kills it when the service is stopped: nothing is serving, there is nothing to keep' do
      service.update_column(:desired_state, 'stopped')
      service.expects(:replace_pod).never
      pod.expects(:kill!)

      service.remove_pod(pod, graceful: true)
    end
  end
end
