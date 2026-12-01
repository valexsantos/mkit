# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.integer :drain_seconds
    t.integer :termination_grace_seconds
  end
end

describe Service do
  let(:service) { described_class.create!(name: 'web') }

  # configure assigns, the caller (create / update!) saves: as it does with the image
  def configure(config)
    service.configure_termination(config)
    service.save!
  end

  before { Service.delete_all }

  describe '#configure_termination' do
    it 'keeps what the service sets' do
      configure('drain_seconds' => 30, 'termination_grace_seconds' => 90)

      assert_equal [30, 90], service.reload.then { |s| [s.drain_seconds, s.termination_grace_seconds] }
    end

    it 'goes back to the configured values when the keys are gone from a later definition' do
      configure('drain_seconds' => 30)
      configure({})

      assert_nil service.reload.drain_seconds
    end

    it 'keeps a drain of zero (off), which is not the same as not saying' do
      configure('drain_seconds' => 0)

      assert_equal 0, service.reload.drain_seconds
    end

    it 'rejects a value that is not a whole number of seconds, before changing anything' do
      configure('drain_seconds' => 7)

      assert_raises(MKIt::InvalidConfigurationException) { service.configure_termination('drain_seconds' => -1) }
      assert_equal 7, service.reload.drain_seconds
    end
  end

  describe '#termination' do
    it 'is the policy: the service values over the configured ones' do
      configure('termination_grace_seconds' => 60)
      policy = service.termination(MKIt::Termination.settings({}))

      assert_equal [5, 60], [policy.drain_seconds, policy.termination_grace_seconds]
    end
  end
end
