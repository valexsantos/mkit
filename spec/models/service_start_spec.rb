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
    t.boolean :ready, default: false, null: false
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
WorkflowRunAttempts.new.up

describe Service do
  let(:service) { described_class.create!(name: 'web') }

  before do
    Pod.delete_all
    Service.delete_all
    MkitJob.stubs(:leaving_pod_ids).returns([])
  end

  def resource(min)
    stub(min_replicas: min)
  end

  def create_saga(name)
    { topic: :create_pod_saga, data: { pod_name: name } }
  end

  describe '#start' do
    before do
      service.stubs(:create_pods_network)
      MkitJob.stubs(:publish)
      MkitJob.stubs(:pending?).returns(false)
    end

    it 'starts the pods that exist' do
      service.stubs(:resource).returns(resource(2))
      a = Pod.create!(name: 'a', service_id: service.id)
      b = Pod.create!(name: 'b', service_id: service.id)
      MkitJob.expects(:publish).with(topic: :start_pod, service_id: service.id, pod_id: a.id)
      MkitJob.expects(:publish).with(topic: :start_pod, service_id: service.id, pod_id: b.id)
      MkitJob.expects(:publish).with(has_entry(topic: :create_pod_saga)).never
      service.start
    end

    it 'creates the pods missing to reach min_replicas, without starting them twice' do
      service.stubs(:resource).returns(resource(3))
      existing = Pod.create!(name: 'a', service_id: service.id)
      MkitJob.expects(:publish).with(topic: :start_pod, service_id: service.id, pod_id: existing.id).once
      MkitJob.expects(:publish).with(has_entries(topic: :create_pod_saga)).twice
      service.start
      assert_equal 3, Pod.where(service_id: service.id).count
    end

    it 'recreates all the pods of a service that lost them' do
      service.stubs(:resource).returns(resource(2))
      MkitJob.expects(:publish).with(has_entries(topic: :create_pod_saga)).twice
      MkitJob.expects(:publish).with(has_entries(topic: :start_pod)).never
      service.start
      pods = Pod.where(service_id: service.id)
      assert_equal 2, pods.count
      assert(pods.all? { |p| p.status == MKIt::Status::CREATED && p.name.size == 12 })
      assert_equal 2, pods.map(&:name).uniq.size
    end

    it 'does not create pods above min_replicas' do
      service.stubs(:resource).returns(resource(1))
      Pod.create!(name: 'a', service_id: service.id)
      Pod.create!(name: 'b', service_id: service.id)
      MkitJob.expects(:publish).with(has_entries(topic: :create_pod_saga)).never
      service.start
      assert_equal 2, Pod.where(service_id: service.id).count
    end

    it 'makes sure the network exists before starting' do
      service.stubs(:resource).returns(resource(1))
      service.expects(:create_pods_network)
      service.start
    end

    it 'expects at least one pod when there is no resource section' do
      service.stubs(:resource).returns(nil)
      MkitJob.expects(:publish).with(has_entries(topic: :create_pod_saga)).once
      service.start
    end
  end

  describe '#spawn_pods' do
    it 'creates the pods and publishes the saga of each' do
      service.stubs(:resource).returns(resource(1))
      published = []
      MkitJob.stubs(:publish).with { |args| published << args[:data][:pod_name] }
      service.spawn_pods(2)
      assert_equal Pod.where(service_id: service.id).pluck(:name).sort, published.sort
    end

    it 'records the image the pods are created with' do
      service.stubs(:image).returns('nginx:1.27')
      MkitJob.stubs(:publish)
      service.spawn_pods(2)
      assert_equal ['nginx:1.27'], Pod.where(service_id: service.id).pluck(:image).uniq
    end

    it 'creates nothing for zero' do
      MkitJob.expects(:publish).never
      service.spawn_pods(0)
    end
  end

  describe '#rollout_next' do
    let(:service) { described_class.create!(name: 'web', version: 2) }

    before do
      service.stubs(:resource).returns(resource(2))
      MkitJob.stubs(:publish)
    end

    def replace_jobs
      jobs = []
      MkitJob.stubs(:publish).with { |args| jobs << args if args[:topic] == :replace_pod_saga }
      jobs
    end

    it 'replaces one old pod, creating the new one first' do
      old = Pod.create!(name: 'a', service_id: service.id, version: 1)
      Pod.create!(name: 'b', service_id: service.id, version: 1)
      jobs = replace_jobs
      service.rollout_next
      assert_equal 1, jobs.size
      assert_equal old.id, jobs.first[:data][:old_pod_id]
      assert_equal 3, Pod.where(service_id: service.id).count
      assert_equal 2, Pod.find_by(name: jobs.first[:data][:pod_name]).version
    end

    it 'treats a pod without version as old' do
      Pod.create!(name: 'a', service_id: service.id)
      Pod.create!(name: 'b', service_id: service.id, version: 2)
      jobs = replace_jobs
      service.rollout_next
      assert_equal 1, jobs.size
    end

    it 'removes the old pods without replacing them when the current version is enough' do
      Pod.create!(name: 'a', service_id: service.id, version: 2)
      Pod.create!(name: 'b', service_id: service.id, version: 2)
      Pod.create!(name: 'c', service_id: service.id, version: 1)
      MkitJob.expects(:publish).with(has_entries(topic: :replace_pod_saga)).never
      service.rollout_next
      assert_equal %w[a b], Pod.where(service_id: service.id).pluck(:name).sort
    end

    it 'completes the replicas once nothing is old' do
      Pod.create!(name: 'a', service_id: service.id, version: 2)
      MkitJob.expects(:publish).with(has_entries(topic: :create_pod_saga)).once
      service.rollout_next
      assert_equal 2, Pod.where(service_id: service.id).count
    end
  end
end
