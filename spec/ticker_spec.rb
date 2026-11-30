# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/ticker'

describe MKIt::Ticker do
  let(:now) { [Time.utc(2026, 11, 30, 10, 0, 0)] }
  let(:calls) { [] }

  def ticker(interval: 0.01, &block)
    block ||= -> { calls << :tick }
    described_class.new(name: 'test loop', interval: interval, clock: -> { now[0] }, &block)
  end

  def wait_until(timeout = 2)
    deadline = Time.now + timeout
    sleep(0.005) until yield || Time.now > deadline
  end

  after { @ticker&.stop }

  it 'ticks every interval until stopped' do
    @ticker = ticker
    @ticker.start
    wait_until { calls.size >= 3 }
    assert_operator calls.size, :>=, 3
    @ticker.stop
    refute @ticker.alive?
  end

  it 'logs a failing tick and goes on, whatever the exception' do
    attempts = 0
    @ticker = ticker do
      attempts += 1
      raise NoMemoryError, 'out of memory' if attempts == 1
      raise ScriptError, 'broken' if attempts == 2

      calls << :tick
    end
    MKItLogger.expects(:error).with(includes('test loop tick failed: NoMemoryError')).once
    MKItLogger.expects(:error).with(includes('test loop tick failed: ScriptError')).once
    @ticker.start
    wait_until { calls.size >= 2 }
    assert @ticker.alive?
    assert_operator calls.size, :>=, 2
  end

  describe '#tick' do
    it 'returns whether it worked and keeps the last error' do
      failing = ticker { raise 'boom' }
      MKItLogger.stubs(:error)
      refute failing.tick
      assert_equal 'boom', failing.last_error.message
      assert ticker.tick
    end

    it 'clears the last error when it works again' do
      works = [false, true]
      t = ticker { raise 'boom' unless works.shift }
      MKItLogger.stubs(:error)
      t.tick
      t.tick
      assert_nil t.last_error
    end

    it 'lets SystemExit through' do
      assert_raises(SystemExit) { ticker { exit }.tick }
    end
  end

  describe '#healthy?' do
    # alive (a thread that sleeps), without ticking by itself: the specs call #tick
    def started(interval: 10)
      t = ticker(interval: interval)
      @sleepers = (@sleepers || []) << Thread.new { sleep }
      t.instance_variable_set(:@thread, @sleepers.last)
      t
    end

    after { @sleepers&.each(&:kill) }

    it 'is not healthy when the loop was never started' do
      refute ticker.healthy?
    end

    it 'is healthy while the last tick is within a few intervals plus the grace of a slow tick' do
      t = started
      t.tick
      now[0] += 30 + described_class::TICK_GRACE
      assert t.healthy?
      now[0] += 1
      refute t.healthy?
    end

    it 'is not healthy when the thread is dead, however recent its last tick' do
      t = started
      t.tick
      t.stop
      refute t.healthy?
    end
  end

  describe '#ticked_within?' do
    it 'is false before the first tick' do
      refute ticker.ticked_within?(10)
    end

    it 'is true while the last tick is recent, false when the loop stops answering' do
      t = ticker
      t.tick
      now[0] += 9
      assert t.ticked_within?(10)
      now[0] += 2
      refute t.ticked_within?(10)
    end

    it 'counts a failed tick too: the loop is alive' do
      MKItLogger.stubs(:error)
      t = ticker { raise 'boom' }
      t.tick
      assert t.ticked_within?(10)
    end
  end
end
