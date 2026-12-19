# frozen_string_literal: true

require 'spec_helper'
require 'mkit/runtime_health'

describe MKIt::RuntimeHealth do
  let(:now) { [Time.utc(2026, 12, 19, 10, 0, 0)] }
  let(:answers) { [] } # what the probe does on each call: true, or an error
  let(:probe) do
    lambda do
      answer = answers.shift
      raise answer if answer.is_a?(Exception)

      answer
    end
  end
  let(:health) { described_class.new(probe: probe, down_after: 2, clock: -> { now.first }) }
  let(:gone) { MKIt::Container::Error.new('cannot reach socket') }

  def check(*results)
    results.each { |result| answers << result; health.check }
  end

  it 'starts down, with no epoch, until the runtime answers' do
    refute health.up?
    assert_equal 0, health.epoch
  end

  it 'goes up on the first answer and opens an epoch' do
    check true

    assert health.up?
    assert_equal 1, health.epoch
  end

  it 'does not go down for one failure, only for down_after in a row' do
    check true, gone
    assert health.up?

    check gone
    refute health.up?
    assert_equal 'cannot reach socket', health.last_error.message
  end

  it 'a failure followed by an answer does not count: the failures must be in a row' do
    check true, gone, true, gone
    assert health.up?
    assert_equal 1, health.epoch
  end

  it 'opens a new epoch every time the runtime comes back' do
    check true, gone, gone, true
    assert_equal 2, health.epoch
    assert health.up?
  end

  it 'tells those who listen about each change, with the epoch' do
    seen = []
    health.on_up { |epoch| seen << [:up, epoch] }
    health.on_down { |epoch| seen << [:down, epoch] }
    check true, true, gone, gone, gone, true

    assert_equal [[:up, 1], [:down, 1], [:up, 2]], seen
  end

  it 'a listener that fails does not stop the others nor the probe' do
    seen = []
    health.on_up { raise 'boom' }
    health.on_up { |epoch| seen << epoch }
    check true

    assert_equal [1], seen
    assert health.up?
  end

  it 'a runtime that restarted between two probes starts a new epoch when asked to' do
    seen = []
    health.on_up { |epoch| seen << epoch }
    check true
    epoch = health.new_epoch

    assert_equal 2, epoch
    assert_equal [1, 2], seen
    assert health.up?
  end

  it 'does not open an epoch while the runtime is down' do
    assert_nil health.new_epoch
    assert_equal 0, health.epoch
  end

  it 'knows when it last changed' do
    check true
    since = health.since
    now[0] += 60
    check true

    assert_equal since, health.since
    now[0] += 60
    check gone, gone
    assert_equal now.first, health.since
  end

  it 'says whether a result of an older epoch still counts' do
    check true
    old = health.epoch
    check gone, gone, true

    refute health.current?(old)
    assert health.current?(health.epoch)
  end

  it 'is a ticker of its own, that the health of the daemon looks at' do
    assert_kind_of MKIt::Ticker, health.ticker
  end

  describe 'reconciled' do
    it 'is not while the pods were not brought in line with the runtime of this epoch' do
      check true
      refute health.reconciled?

      health.reconciled(health.epoch)
      assert health.reconciled?
    end

    it 'does not take the result of an epoch that is over' do
      check true
      old = health.epoch
      check gone, gone, true
      health.reconciled(old)

      refute health.reconciled?
    end

    it 'is not anymore when the runtime goes away, nor in the next epoch until it is done again' do
      check true
      health.reconciled(health.epoch)
      check gone, gone
      refute health.reconciled?

      check true
      refute health.reconciled?
    end
  end

  describe '#answers?' do
    it 'asks the runtime without counting anything' do
      alive = [false]
      health = described_class.new(probe: -> { raise MKIt::Container::Error, 'gone' unless alive.first }, down_after: 1)
      health.check

      refute health.answers?
      alive[0] = true

      assert health.answers?
      refute health.up?
      assert_equal 0, health.epoch
    end
  end
end
