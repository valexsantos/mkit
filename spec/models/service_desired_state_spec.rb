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
Service.reset_column_information
WorkflowRun.reset_column_information

# a stopped service is not rolled out, one replacement runs at a time, and `start` takes the rollout up again
describe Service do
  let(:service) { described_class.create!(name: 'web', version: 2) }

  before do
    WorkflowRun.delete_all
    Pod.delete_all
    Service.delete_all
    service.stubs(:resource).returns(stub(min_replicas: 2))
    service.stubs(:create_pods_network)
    MkitJob.stubs(:publish)
    MkitJob.stubs(:leaving_pod_ids).returns([])
  end

  def replace_in_flight(old_pod, status: WorkflowRun::WAITING, service_id: service.id)
    WorkflowRun.create!(name: 'replace_pod', status: status, service_id: service_id,
                        context: { 'pod_name' => 'new', 'old_pod_id' => old_pod.id, 'service_id' => service_id })
  end

  def replace_jobs
    jobs = []
    MkitJob.stubs(:publish).with { |args| jobs << args if args[:topic] == :replace_pod_saga }
    jobs
  end

  it 'runs when it is new' do
    assert service.wanted_running?
  end

  describe '#stop' do
    it 'wants the service stopped, and the rollouts in progress cancelled, before the pods go' do
      pod = Pod.create!(name: 'a', service_id: service.id, version: 2)
      MkitJob.expects(:publish).with(topic: :cancel_rollout, service_id: service.id).in_sequence(sequence('stop'))
      MkitJob.expects(:publish).with(topic: :stop_pod, service_id: service.id, pod_id: pod.id).in_sequence(sequence('stop'))
      service.stop

      refute service.reload.wanted_running?
    end
  end

  describe '#start' do
    before { service.update_column(:desired_state, 'stopped') }

    it 'wants the service running' do
      service.start

      assert service.reload.wanted_running?
    end

    it 'takes the rollout up again: the pods that stayed on an old version are replaced' do
      Pod.create!(name: 'a', service_id: service.id, version: 1)
      Pod.create!(name: 'b', service_id: service.id, version: 1)
      jobs = replace_jobs
      service.start

      assert_equal 1, jobs.size
    end
  end

  describe '#rollout_next' do
    before do
      Pod.create!(name: 'a', service_id: service.id, version: 1)
      Pod.create!(name: 'b', service_id: service.id, version: 1)
    end

    it 'does nothing while the service is stopped: an update only records the new version' do
      service.update_column(:desired_state, 'stopped')
      MkitJob.expects(:publish).never
      service.rollout_next

      assert_equal 2, Pod.where(service_id: service.id).count
    end

    it 'does not start a second replacement while one is in progress (an update in the middle of a rollout)' do
      replace_in_flight(Pod.find_by(name: 'a'))
      MkitJob.expects(:publish).never
      service.rollout_next

      assert_equal 2, Pod.where(service_id: service.id).count
    end

    [WorkflowRun::RUNNING, WorkflowRun::WAITING, WorkflowRun::RETRYING, WorkflowRun::COMPENSATING].each do |status|
      it "counts a replacement that is #{status}" do
        replace_in_flight(Pod.find_by(name: 'a'), status: status)
        MkitJob.expects(:publish).never
        service.rollout_next
      end
    end

    it 'goes on once the replacement is over' do
      replace_in_flight(Pod.find_by(name: 'a'), status: WorkflowRun::COMPLETED)
      jobs = replace_jobs
      service.rollout_next

      assert_equal 1, jobs.size
    end

    it 'goes on when the replacement that is running is already past retiring its old pod (it is asking for the next)' do
      gone = Pod.create!(name: 'c', service_id: service.id, version: 1)
      replace_in_flight(gone, status: WorkflowRun::RUNNING)
      gone.destroy
      jobs = replace_jobs
      service.rollout_next

      assert_equal 1, jobs.size
    end

    it 'does not mind the replacements of other services' do
      replace_in_flight(Pod.find_by(name: 'a'), service_id: service.id + 100)
      jobs = replace_jobs
      service.rollout_next

      assert_equal 1, jobs.size
    end
  end

  describe 'when the service goes away' do
    it 'cancels the rollouts in progress' do
      MkitJob.expects(:publish).with(topic: :cancel_rollout, service_id: service.id)
      MkitJob.expects(:publish).with(topic: :destroy_proxy_config, service_id: service.id, data: { filename: 'web.cfg' })
      service.stubs(:proxy_filename).returns('web.cfg')
      service.send(:clean_up)
    end
  end
end
