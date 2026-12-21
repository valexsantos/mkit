# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require 'mkit/app/model/mkit_job'
require 'mkit/app/model/workflow_run'
require_relative '../../db/migrate/018_service_termination'
require_relative '../../db/migrate/022_service_autoscale'
require_relative '../../db/migrate/023_service_autoscale_config'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.integer :version
    t.string :desired_state, default: 'running', null: false
  end
end
ServiceTermination.new.up
ServiceAutoscale.new.up
ServiceAutoscaleConfig.new.up
Service.reset_column_information

# the autoscale block of a service and what an update does with the autoscaler it had
describe Service do
  let(:service) { described_class.create!(name: 'web', version: 1) }
  let(:resource) { Struct.new(:min_replicas, :max_replicas).new(2, 6) }
  let(:block) { { 'target' => 60, 'scale_down' => { 'window' => 120 } } }

  before do
    described_class.delete_all
    service.stubs(:resource).returns(resource)
  end

  def parsed(section, cpu: '500m') = service.parse_autoscale('autoscale' => section, 'resources' => { 'requests' => { 'cpu' => cpu } })

  describe '#parse_autoscale' do
    it 'is nothing without the block' do
      assert_nil service.parse_autoscale({})
    end

    it 'reads the block, with the CPU request of the same definition' do
      assert_equal [60, 30, 120], parsed(block).to_a
    end

    it 'refuses a block without the CPU request' do
      error = assert_raises(MKIt::InvalidConfigurationException) { service.parse_autoscale('autoscale' => {}) }

      assert_match(/needs resources.requests.cpu/, error.message)
    end
  end

  describe '#configure_autoscale' do
    it 'keeps the block as the service has it' do
      service.configure_autoscale(parsed(block))

      assert service.autoscaled?
      assert_equal [60, 30, 120], service.autoscale.to_a
      assert_equal [60, 30, 120], service.reload.autoscale.to_a
    end

    it 'has no autoscale without the block, and the autoscaler is off' do
      service.update_columns(hpa_enabled: true, desired_replicas: 4)
      service.configure_autoscale(nil)

      refute service.autoscaled?
      assert_nil service.autoscale
      refute service.hpa_enabled
      assert_nil service.desired_replicas
    end

    it 'keeps the autoscaler on, and the desired replicas inside the new bounds, when the block is still there' do
      service.update_columns(hpa_enabled: true, desired_replicas: 9)
      service.configure_autoscale(parsed(block))

      assert service.hpa_enabled
      assert_equal 6, service.desired_replicas
    end

    it 'leaves the desired replicas as they are, inside the bounds, with the autoscaler on' do
      service.update_columns(hpa_enabled: true, desired_replicas: 4)
      service.configure_autoscale(parsed(block))

      assert_equal 4, service.desired_replicas
    end

    it 'turns the autoscaler on with the block, even when the operator had turned it off' do
      service.update_columns(hpa_enabled: false)
      service.configure_autoscale(parsed(block))

      assert service.hpa_enabled
    end

    it 'turns the autoscaler on for a new service with the block' do
      service.configure_autoscale(parsed(block))

      assert service.hpa_enabled
      assert_nil service.desired_replicas
    end

    it 'keeps the pods a service has, inside the new bounds, when the block turns the autoscaler on' do
      service.update_columns(hpa_enabled: false, desired_replicas: 9)
      service.configure_autoscale(parsed(block))

      assert_equal 6, service.desired_replicas
    end

    it 'leaves the autoscaler off when there is nothing to scale (min and max are the same)' do
      service.stubs(:resource).returns(Struct.new(:min_replicas, :max_replicas).new(3, 3))
      service.update_columns(desired_replicas: 3)
      service.configure_autoscale(parsed(block))

      assert service.autoscaled?
      refute service.hpa_enabled
      assert_nil service.desired_replicas
    end
  end
end
