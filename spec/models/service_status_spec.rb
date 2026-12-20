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
    t.string :status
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
    t.datetime :started_at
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

# the pod of a service is found by its name or id, and the replicas that are missing are told
describe Service do
  let(:service) { described_class.create!(name: 'web', version: 2) }

  before do
    WorkflowRun.delete_all
    Pod.delete_all
    Service.delete_all
  end

  # the pod in each phase, as the supervisor, the probes and the container events leave it
  PODS = {
    'RUNNING' => { live: true, started_at: Time.now, desired_state: 'running' },
    'STARTING' => { live: true, started_at: Time.now, startup_ok: false, desired_state: 'running' },
    'CREATING' => { desired_state: 'running' },
    'FAILED' => { creation_error: 'no such image', desired_state: 'stopped' },
    'RESTARTING' => { live: false, started_at: Time.now, desired_state: 'running' },
    'STOPPED' => { live: false, started_at: Time.now, desired_state: 'stopped' }
  }.freeze

  def pods(*phases)
    phases.each_with_index { |phase, i| service.pod.create!({ name: "pod#{i}", version: 2 }.merge(PODS.fetch(phase))) }
  end

  def status(*phases)
    pods(*phases)
    service.reload.status
  end

  describe '#status, from the phases of its pods' do
    it 'is RUNNING when every pod runs' do
      assert_equal 'RUNNING', status('RUNNING', 'RUNNING')
    end

    it 'is CREATING while it has no pods, and while none of them has started' do
      assert_equal 'CREATING', status
      assert_equal 'CREATING', described_class.create!(name: 'db', version: 2).tap { |s|
        s.pod.create!({ name: 'x', version: 2 }.merge(PODS['CREATING']))
      }.status
    end

    it 'is RUNNING while the pods that do not run yet are only starting (a start, a rollout)' do
      assert_equal 'RUNNING', status('RUNNING', 'STARTING', 'CREATING')
    end

    it 'is FAILED when no pod runs and one could not be created' do
      assert_equal 'FAILED', status('FAILED')
    end

    it 'is RESTARTING when no pod runs and they are all coming back' do
      assert_equal 'RESTARTING', status('RESTARTING', 'RESTARTING')
    end

    it 'is DEGRATED (the spelling the API has always had) when some run and some failed, restart or stopped' do
      assert_equal 'DEGRATED', status('RUNNING', 'FAILED')
    end

    it 'is DEGRATED when one pod is in a restart loop and the others run' do
      assert_equal 'DEGRATED', status('RUNNING', 'RESTARTING')
    end

    it 'is STOPPED when it was stopped on purpose, whatever its pods say' do
      service.update_column(:desired_state, 'stopped')

      assert_equal 'STOPPED', status('STOPPED', 'RUNNING')
    end

    it 'is not stored: it follows the pods on the next read' do
      pods('FAILED')
      assert_equal 'FAILED', service.reload.status
      service.pod.first.update!(PODS['RUNNING'].merge(creation_error: nil))
      assert_equal 'RUNNING', service.reload.status
    end
  end
end
