# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require_relative '../../db/migrate/018_service_termination'
require_relative '../../db/migrate/022_service_autoscale'
require_relative '../../db/migrate/023_service_autoscale_config'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.integer :version
    t.string :desired_state, default: 'running', null: false
  end
  create_table :pods, force: true do |t|
    t.integer :service_id
    t.integer :version
  end
end
ServiceTermination.new.up
ServiceAutoscale.new.up
ServiceAutoscaleConfig.new.up
Service.reset_column_information

# turning the autoscaler of a service on and off, and what it says of itself
describe Service do
  let(:resource) { Struct.new(:min_replicas, :max_replicas, :cpu_requests).new(2, 6, '500m') }
  let(:service) { described_class.create!(name: 'web', version: 1, autoscale_target: 70, autoscale_scale_up_window: 30, autoscale_scale_down_window: 300) }

  before do
    described_class.delete_all
    service.stubs(:resource).returns(resource)
  end

  def refused = assert_raises(MKIt::InvalidConfigurationException) { yield }

  describe '#enable_hpa!' do
    it 'turns it on, with the replicas it has inside the bounds' do
      service.update_column(:desired_replicas, 9)
      service.enable_hpa!

      assert service.reload.hpa_enabled
      assert_equal 6, service.desired_replicas
    end

    it 'keeps the desired replicas it has, when they are inside the bounds' do
      service.update_column(:desired_replicas, 4)
      service.enable_hpa!

      assert_equal 4, service.reload.desired_replicas
    end

    it 'starts from the min when there is no desired' do
      service.enable_hpa!

      assert_equal 2, service.reload.desired_replicas
    end

    it 'is refused without an autoscale block: the service has no autoscaler' do
      service.update_column(:autoscale_target, nil)

      assert_match(/has no autoscale block/, refused { service.enable_hpa! }.message)
      refute service.reload.hpa_enabled
    end

    it 'is refused when the min and the max are the same: there is nothing to scale' do
      resource.max_replicas = 2

      assert_match(/same/, refused { service.enable_hpa! }.message)
    end
  end

  describe '#disable_hpa!' do
    it 'turns it off and leaves the desired replicas as they are' do
      service.update_columns(hpa_enabled: true, desired_replicas: 4)
      service.disable_hpa!

      refute service.reload.hpa_enabled
      assert_equal 4, service.desired_replicas
    end
  end

  describe '#hpa_status' do
    before { service.update_columns(hpa_enabled: true, desired_replicas: 3, last_scaled_at: Time.utc(2026, 12, 20, 21, 0, 0)) }

    it 'says what the autoscaler sees and wants' do
      service.stubs(:active_pods).returns(Array.new(3) { :pod })
      status = service.hpa_status(utilization: 0.834, cpus: 8)

      assert_equal({ 'configured' => true, 'enabled' => true, 'current' => 3, 'desired' => 3, 'min' => 2, 'max' => 6,
                     'target' => 70, 'utilization' => 83.4, 'last_scaled_at' => '2026-12-20T21:00:00Z', 'warnings' => [] }, status)
    end

    it 'says there is no reading (nil), not zero' do
      service.stubs(:active_pods).returns([])

      assert_nil service.hpa_status(utilization: nil, cpus: 8)['utilization']
    end

    it 'warns when the most pods ask for more CPU than the host has' do
      service.stubs(:active_pods).returns([])
      warnings = service.hpa_status(utilization: nil, cpus: 2)['warnings']

      assert_equal 1, warnings.size
      assert_match(/max_replicas \(6\) x requests.cpu \(500m\) is 3.0 cores.*2/, warnings.first)
    end

    it 'says it is not configured for a service without the block' do
      service.update_columns(autoscale_target: nil, hpa_enabled: false)
      service.stubs(:active_pods).returns([])
      status = service.hpa_status(utilization: nil, cpus: 8)

      assert_equal [false, false, nil], status.values_at('configured', 'enabled', 'target')
    end
  end
end
