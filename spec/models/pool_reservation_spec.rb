# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'mkit/app/model/pool'

# An address is taken by reading the leases that exist and writing a new one, and the lease is only seen by the others
# when the transaction that creates the service commits: two services created together must not do it together.
describe Pool do
  describe '.reserving' do
    it 'lets one at a time in, whoever asks' do
      inside = Queue.new
      release = Queue.new
      order = []
      first = Thread.new do
        described_class.reserving do
          order << :first_in
          inside << :go
          release.pop
          order << :first_out
        end
      end
      inside.pop
      second = Thread.new { described_class.reserving { order << :second_in } }
      sleep 0.1 # the second one is waiting for the first
      refute_includes order, :second_in
      release << :go
      [first, second].each(&:join)

      assert_equal %i[first_in first_out second_in], order
    end

    it 'answers what the block answers' do
      assert_equal 42, described_class.reserving { 42 }
    end

    it 'may be asked again from inside (a service creation reserves inside its own lock)' do
      assert_equal :inner, described_class.reserving { described_class.reserving { :inner } }
    end

    it 'lets the next one in when the block raises' do
      assert_raises(RuntimeError) { described_class.reserving { raise 'boom' } }

      assert_equal :ok, described_class.reserving { :ok }
    end
  end
end
