# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require 'mkit/app/model/pool'
require 'mkit/utils'

ActiveRecord::Schema.define do
  create_table(:services, force: true) { |t| t.string :name }
  create_table :pools, force: true do |t|
    t.string :name
    t.string :ip
    t.string :range
    t.string :netmask
    t.string :status
    t.boolean :preferred, default: false
  end
  create_table :leases, force: true do |t|
    t.string :pool_id
    t.string :service_id
    t.string :interface_name
    t.string :interface_type
    t.string :status
    t.string :ip
    t.datetime :expires_at
  end
end

# the interface of a service is named after this MKIt, so two of them on one machine do not take the same one
describe Pool do
  let(:pool) { described_class.create!(name: 'mkit', ip: '10.210.198.1', range: '10-200', netmask: '24') }

  before do
    Lease.delete_all
    Pool.delete_all
  end

  after { MKIt::Config.instance_variable_set(:@config, nil) }

  it 'names the interface of a lease v<name><last byte of its address>' do
    MKIt::Utils.stubs(:me).returns('blue')

    lease = pool.request_for(nil)

    assert_equal 'vblue10', lease.interface_name
    assert_equal '10.210.198.10', lease.ip
  end

  it 'is vmkit<n> for the default name, as it always was' do
    lease = pool.request_for(nil)

    assert_equal 'vmkit10', lease.interface_name
  end
end
