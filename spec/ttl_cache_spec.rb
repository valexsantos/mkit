# frozen_string_literal: true

require 'spec_helper'
require 'mkit/ttl_cache'

describe MKIt::TtlCache do
  let(:now) { [Time.utc(2026, 11, 30, 12, 0, 0)] }
  let(:cache) { described_class.new(ttl: 60, clock: -> { now.first }) }

  def advance(seconds)
    now[0] += seconds
  end

  it 'computes a value once inside the ttl' do
    calls = 0
    2.times { cache.fetch(:usage) { calls += 1 } }
    advance(59)
    cache.fetch(:usage) { calls += 1 }

    assert_equal 1, calls
  end

  it 'computes it again when the ttl is over' do
    calls = 0
    cache.fetch(:usage) { calls += 1 }
    advance(60)

    assert_equal 2, cache.fetch(:usage) { calls += 1 }
  end

  it 'keeps one value for each key' do
    assert_equal 1, cache.fetch(:a) { 1 }
    assert_equal 2, cache.fetch(:b) { 2 }
    assert_equal 1, cache.fetch(:a) { 99 }
  end

  it 'does not keep a computation that raised, and the next call tries again' do
    assert_raises(RuntimeError) { cache.fetch(:usage) { raise 'daemon is down' } }

    assert_equal 7, cache.fetch(:usage) { 7 }
  end

  it 'keeps a nil that was computed' do
    calls = 0
    2.times { cache.fetch(:usage) { calls += 1; nil } }

    assert_equal 1, calls
  end

  it 'computes once when many threads ask at the same time' do
    calls = 0
    shared = cache # a `let` is not safe to be first called by many threads: each could make its own cache
    10.times.map { Thread.new { shared.fetch(:usage) { sleep 0.01; calls += 1 } } }.each(&:join)

    assert_equal 1, calls
  end
end
