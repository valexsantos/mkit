# frozen_string_literal: true

require 'spec_helper'
require 'mkit/watchdog/result'
require 'mkit/watchdog/tracker'

describe MKIt::Watchdog::Tracker do
  let(:t0) { Time.utc(2026, 11, 25, 10, 0, 0) }
  let(:probe) { OpenStruct.new(interval: 10, failure_threshold: 3, success_threshold: 2, initial_delay: 5) }
  let(:tracker) { described_class.new(probe, started_at: t0) }
  let(:good) { MKIt::Watchdog::Result.pass }
  let(:bad) { MKIt::Watchdog::Result.fail('down') }

  describe '#due?' do
    it 'waits for the initial delay' do
      refute tracker.due?(t0 + 4)
      assert tracker.due?(t0 + 5)
    end

    it 'then runs every interval' do
      tracker.record(good, t0 + 5)
      refute tracker.due?(t0 + 14)
      assert tracker.due?(t0 + 15)
    end

    it 'adds the start delay (restart backoff) to the initial delay' do
      delayed = described_class.new(probe, started_at: t0, start_delay: 20)
      refute delayed.due?(t0 + 24)
      assert delayed.due?(t0 + 25)
    end
  end

  describe '#record' do
    it 'is unknown until a threshold is reached' do
      assert_equal :unknown, tracker.status
      assert_nil tracker.record(good, t0 + 5)
      assert_equal :unknown, tracker.status
    end

    it 'turns healthy after success_threshold successes in a row, reporting it once' do
      assert_nil tracker.record(good, t0 + 5)
      assert_equal :healthy, tracker.record(good, t0 + 15)
      assert_nil tracker.record(good, t0 + 25)
      assert_equal :healthy, tracker.status
    end

    it 'turns unhealthy after failure_threshold failures in a row, reporting it once' do
      assert_nil tracker.record(bad, t0 + 5)
      assert_nil tracker.record(bad, t0 + 15)
      assert_equal :unhealthy, tracker.record(bad, t0 + 25)
      assert_nil tracker.record(bad, t0 + 35)
    end

    it 'a success breaks the run of failures' do
      2.times { |i| tracker.record(bad, t0 + 5 + (10 * i)) }
      tracker.record(good, t0 + 25)
      assert_nil tracker.record(bad, t0 + 35)
      assert_equal :unknown, tracker.status
    end

    it 'recovers: unhealthy then healthy reports both changes' do
      3.times { |i| tracker.record(bad, t0 + 5 + (10 * i)) }
      tracker.record(good, t0 + 35)
      assert_equal :healthy, tracker.record(good, t0 + 45)
    end

    it 'keeps the message of the last failure' do
      tracker.record(bad, t0 + 5)
      assert_equal 'down', tracker.last_message
    end
  end
end
