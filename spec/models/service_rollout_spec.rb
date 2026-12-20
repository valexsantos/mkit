# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require 'mkit/app/model/mkit_job'
require_relative '../../db/migrate/015_pod_desired_state'
require_relative '../../db/migrate/018_service_termination'
require_relative '../../db/migrate/020_service_desired_state'
require_relative '../../db/migrate/022_service_autoscale'
require_relative '../../db/migrate/023_service_autoscale_config'
require_relative '../../db/migrate/013_create_workflow_runs'
require_relative '../../db/migrate/014_workflow_run_attempts'
require_relative '../../db/migrate/016_pod_startup_ok'
require_relative '../../db/migrate/017_pod_creation_error'
require_relative '../../db/migrate/019_pod_draining'
require_relative '../../db/migrate/024_pod_ready_at'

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
  create_table :service_configs, force: true do |t|
    t.integer :service_id
    t.string :key
    t.string :value
    t.string :ctype
    t.integer :version
  end
  create_table :service_ports, force: true do |t|
    t.integer :service_id
    t.integer :version
  end
  create_table :dns_hosts, force: true do |t|
    t.integer :pod_id
    t.integer :service_id
    t.string :name
    t.string :ip
  end
end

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
CreateWorkflowRuns.new.up

# `mkit rollout`: the pods are replaced by new ones without the definition changing (for what only changes when a
# container is created, like the variables of every pod in mkit_config.yml)
describe Service do
  let(:service) { described_class.create!(name: 'web', version: 2) }

  before do
    Pod.delete_all
    ServiceConfig.delete_all
    Service.delete_all
    service.stubs(:resource).returns(stub(min_replicas: 2))
    MkitJob.stubs(:publish)
    MkitJob.stubs(:leaving_pod_ids).returns([])
  end

  describe '#rollout!' do
    it 'makes a new version, so that every pod is older than the service' do
      Pod.create!(name: 'a', service_id: service.id, version: 2)

      service.rollout!

      assert_equal 3, service.reload.version
    end

    it 'keeps the version of what the definition has (its environment) in step with the service' do
      service.service_config << ServiceConfig.create(service: service, key: 'A', value: 'b')
      service.save!

      service.rollout!

      assert_equal [3], ServiceConfig.where(service_id: service.id).pluck(:version)
    end

    it 'starts replacing the pods, one at a time' do
      old = Pod.create!(name: 'a', service_id: service.id, version: 2)
      Pod.create!(name: 'b', service_id: service.id, version: 2)
      jobs = []
      MkitJob.stubs(:publish).with { |args| jobs << args if args[:topic] == :replace_pod_saga }

      service.rollout!

      assert_equal [old.id], jobs.map { |job| job[:data][:old_pod_id] }
    end

    it 'does not touch a stopped service, which is rolled out when it starts' do
      service.update_column(:desired_state, 'stopped')
      Pod.create!(name: 'a', service_id: service.id, version: 2)
      MkitJob.expects(:publish).never

      service.rollout!

      assert_equal 3, service.reload.version
    end
  end
end
