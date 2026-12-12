# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require 'mkit/utils'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.string :pods_network
  end
end

# the network of the pods that do not name one is the one of this MKIt
describe Service do
  let(:service) { described_class.new(name: 'web') }

  describe '#network_from' do
    it 'is the name of this MKIt when the configuration has no network' do
      MKIt::Utils.stubs(:me).returns('blue')

      assert_equal 'blue', service.network_from({})
      assert_equal 'blue', service.network_from('network' => '')
    end

    it 'is mkit by default' do
      assert_equal 'mkit', service.network_from({})
    end

    it 'is the network the service asks for' do
      MKIt::Utils.stubs(:me).returns('blue')

      assert_equal 'backend', service.network_from('network' => 'backend')
    end
  end
end
