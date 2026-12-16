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
ServiceTermination.new.up
ServiceDesiredState.new.up
WorkflowRun.reset_column_information

# the pod of a service is found by its name or id, and the replicas that are missing are told
describe Service do
  let(:service) { described_class.create!(name: 'web', version: 2) }

  before do
    WorkflowRun.delete_all
    Pod.delete_all
    Service.delete_all
    service.stubs(:resource).returns(stub(min_replicas: 2))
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

  describe '#replicas_missing?' do
    it 'is true when there are fewer pods than min_replicas and none of an older version' do
      add_pod('aaaaaaaaaaaa')

      assert service.replicas_missing?
    end

    it 'is false when the replicas are complete' do
      add_pod('aaaaaaaaaaaa')
      add_pod('bbbbbbbbbbbb')

      refute service.replicas_missing?
    end

    it 'is false while a pod of an older version is left: the rollout takes care of it' do
      add_pod('aaaaaaaaaaaa', version: 1)

      refute service.replicas_missing?
    end

    it 'is false for a service that is not wanted running' do
      service.update_column(:desired_state, 'stopped')
      add_pod('aaaaaaaaaaaa')

      refute service.replicas_missing?
    end
  end
end
