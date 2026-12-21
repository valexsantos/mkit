# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
  end
end

# two services created together must not take the same address or name: a creation runs alone
describe Service do
  let(:yaml) { { 'service' => { 'name' => 'web' } } }

  describe '.create' do
    it 'runs inside the lock of the reservations' do
      Pool.expects(:reserving).yields.returns(:created)
      Service.stubs(:find_by_name).returns(nil)
      Service.expects(:create_in_transaction).with(yaml['service']).returns(:created)

      assert_equal :created, described_class.create(yaml)
    end

    it 'looks for the name inside the lock too, so a name is not taken twice' do
      Pool.expects(:reserving).yields
      Service.stubs(:find_by_name).with('web').returns(stub('existing'))
      Service.expects(:create_in_transaction).never

      assert_raises(MKIt::ServiceAlreadyExists) { described_class.create(yaml) }
    end

    it 'refuses a key it does not know (a typo is not ignored), before it reserves anything' do
      Pool.expects(:reserving).never
      error = assert_raises(MKIt::InvalidConfigurationException) do
        described_class.create('service' => { 'name' => 'web', 'enviroment' => { 'A' => 'b' } })
      end

      assert_match(/service has an unknown key 'enviroment' \(/, error.message)
    end

    it 'knows every key a definition may have' do
      keys = %w[name image command network ingress resources autoscale probes volumes environment drain_seconds termination_grace_seconds]
      Pool.expects(:reserving).yields.returns(:created)
      Service.stubs(:find_by_name).returns(nil)
      Service.stubs(:create_in_transaction).returns(:created)

      assert_equal :created, described_class.create('service' => keys.to_h { |k| [k, nil] })
    end

    it 'does not let two creations overlap' do
      Service.stubs(:find_by_name).returns(nil)
      running = Queue.new
      release = Queue.new
      overlap = false
      active = 0
      Service.stubs(:create_in_transaction).with do
        overlap = true if active.positive?
        active += 1
        running << :in
        release.pop
        active -= 1
        true
      end.returns(:ok)

      first = Thread.new { described_class.create(yaml) }
      running.pop
      second = Thread.new { described_class.create(yaml) }
      sleep 0.1
      release << :go
      release << :go
      [first, second].each(&:join)

      refute overlap
    end
  end

  describe '#update!' do
    it 'refuses a key it does not know, before it changes anything' do
      service = described_class.new(name: 'web')

      assert_raises(MKIt::InvalidConfigurationException) do
        service.update!('service' => { 'name' => 'web', 'volumens' => [] })
      end
    end
  end
end
