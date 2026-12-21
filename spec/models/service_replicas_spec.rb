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
require_relative '../../db/migrate/024_pod_ready_at'
require_relative '../../db/migrate/020_service_desired_state'
require_relative '../../db/migrate/022_service_autoscale'
require_relative '../../db/migrate/023_service_autoscale_config'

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
PodReadyAt.new.up
ServiceTermination.new.up
ServiceDesiredState.new.up
ServiceAutoscale.new.up
ServiceAutoscaleConfig.new.up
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

  describe '#settled?' do
    it 'is true when the pods are what the service wants: none missing, none in excess, none of an older version' do
      add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')

      assert service.settled?
    end

    it 'is false with pods missing or in excess' do
      add_pod('aaaaaaaaaaaa')
      refute service.settled?

      2.times { |i| add_pod("more#{i}") }
      refute service.settled?
    end

    it 'is false while a pod of an older version is left (a rollout)' do
      add_pod('aaaaaaaaaaaa', version: 1)
      add_pod('bbbbbbbbbbbb')

      refute service.settled?
    end

    it 'is false for a service that is stopped' do
      add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')
      service.update_column(:desired_state, 'stopped')

      refute service.settled?
    end
  end

  describe '#check_scale' do
    let(:resource) { Struct.new(:min_replicas, :max_replicas).new(2, 4) }

    before { service.stubs(:resource).returns(resource) }

    def refused(request) = assert_raises(MKIt::InvalidConfigurationException) { service.check_scale(request) }

    it 'accepts a number between the bounds, and bounds that keep their order' do
      service.check_scale(replicas: 3)
      service.check_scale(min_replicas: 1, max_replicas: 8)
      service.check_scale(replicas: 6, max_replicas: 6)
    end

    it 'refuses a number outside the bounds (the new ones when they come with it)' do
      assert_match(/replicas \(6\) must be between min_replicas \(2\) and max_replicas \(4\)/, refused(replicas: 6).message)
      assert_match(/must be between/, refused(replicas: 1).message)
      assert_match(/must be between/, refused(replicas: 2, min_replicas: 3).message)
    end

    it 'refuses a min above the max, mixing the new value with the current one' do
      assert_match(/min_replicas \(5\) must be less or equal than max_replicas \(4\)/, refused(min_replicas: 5).message)
      assert_match(/must be less or equal/, refused(max_replicas: 1).message)
    end
  end

  describe '#scale!' do
    let(:resource) { Struct.new(:min_replicas, :max_replicas) { def bounds!(min, max) = (self.min_replicas, self.max_replicas = min, max) }.new(2, 4) }

    before do
      service.stubs(:resource).returns(resource)
      service.update_column(:hpa_enabled, true)
    end

    it 'sets the desired replicas and turns the autoscaler off, with no new version and nothing else done now' do
      service.expects(:rollout_next).never
      service.expects(:spawn_pods).never
      MkitJob.expects(:publish).never

      service.scale!(replicas: 3)
      service.reload

      assert_equal 3, service.desired_replicas
      refute service.hpa_enabled
      assert_equal [2, 4], [resource.min_replicas, resource.max_replicas]
      assert_equal 2, service.version
    end

    it 'changes only the bounds when it is given only them: the autoscaler and the desired stay' do
      service.update_column(:desired_replicas, 3)
      service.scale!(min_replicas: 3, max_replicas: 6)
      service.reload

      assert_equal [3, 6], [resource.min_replicas, resource.max_replicas]
      assert_equal 3, service.desired_replicas
      assert service.hpa_enabled
    end

    it 'brings the desired back inside bounds that moved past it' do
      service.update_column(:desired_replicas, 4)
      service.scale!(max_replicas: 3)

      assert_equal 3, service.reload.desired_replicas
    end

    describe 'when it is the autoscaler that asks (source: hpa)' do
      it 'sets the desired replicas and the time, and leaves the autoscaler on' do
        Time.stubs(:now).returns(Time.at(5_000))
        service.scale!(replicas: 3, source: 'hpa')
        service.reload

        assert_equal 3, service.desired_replicas
        assert_equal Time.at(5_000), service.last_scaled_at
        assert service.hpa_enabled
      end

      it 'keeps it inside the bounds' do
        service.scale!(replicas: 9, source: 'hpa')

        assert_equal 4, service.reload.desired_replicas
      end

      it 'does nothing when the autoscaler was turned off meanwhile (the operator took over)' do
        service.update_columns(hpa_enabled: false, desired_replicas: 2)
        service.scale!(replicas: 4, source: 'hpa')
        service.reload

        assert_equal 2, service.desired_replicas
        assert_nil service.last_scaled_at
      end
    end

    it 'saves nothing when it is refused' do
      assert_raises(MKIt::InvalidConfigurationException) { service.scale!(replicas: 9) }

      assert_equal [2, 4], [resource.min_replicas, resource.max_replicas]
      assert_nil service.reload.desired_replicas
      assert service.hpa_enabled
    end

    it 'is what makes the replicas off, for the supervisor to find' do
      add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')
      refute service.replicas_off?

      service.scale!(replicas: 3)
      assert service.replicas_off?
      service.scale!(replicas: 2)
      refute service.replicas_off?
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
