# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/health'

describe MKIt::Health do
  let(:t0) { Time.utc(2026, 11, 30, 10, 0, 0) }

  def ticker(healthy:, last_tick_at: t0, last_error: nil)
    stub(healthy?: healthy, last_tick_at: last_tick_at, last_error: last_error)
  end

  it 'looks at the loops of the daemon in the system registry' do
    system = {}
    described_class::LOOPS.each { |name| system[name] = stub(ticker: ticker(healthy: true)) }
    health = described_class.of(system)
    assert health.healthy?
    assert_equal %w[runtime_health watchdog supervisor workflow_timer workflow_janitor job_manager job_janitor collector autoscaler], health.lines.map(&:name)
  end

  it 'lists each thread of a component that has several, as name_1, name_2' do
    system = {}
    described_class::LOOPS.each { |name| system[name] = stub(ticker: ticker(healthy: true)) }
    system[:job_manager] = stub(tickers: [ticker(healthy: true), ticker(healthy: false)])
    lines = described_class.of(system).lines

    assert_equal %w[job_manager_1 job_manager_2], lines.map(&:name).grep(/job_manager/)
    assert_equal %w[job_manager_2], lines.reject(&:healthy).map(&:name)
  end

  it 'is healthy when every loop is' do
    health = described_class.new('watchdog' => ticker(healthy: true), 'supervisor' => ticker(healthy: true))
    assert health.healthy?
  end

  it 'is not healthy when one loop is stuck, and says which' do
    health = described_class.new('watchdog' => ticker(healthy: true), 'supervisor' => ticker(healthy: false))
    refute health.healthy?
    assert_equal %w[supervisor], health.lines.reject(&:healthy).map(&:name)
  end

  it 'reports each loop with its last tick and last error' do
    health = described_class.new(
      'watchdog' => ticker(healthy: true),
      'supervisor' => ticker(healthy: false, last_error: StandardError.new('boom')),
      'janitor' => ticker(healthy: false, last_tick_at: nil)
    )
    lines = health.to_s.lines.map(&:strip)
    assert_equal 'watchdog    ok       last tick 2026-11-30T10:00:00Z', lines[0]
    assert_equal 'supervisor  STUCK    last tick 2026-11-30T10:00:00Z (last error: boom)', lines[1]
    assert_equal 'janitor     STUCK    never ticked', lines[2]
  end

  it 'is a hash for the api: whether it is healthy and each loop with its last tick and last error' do
    health = described_class.new(
      'watchdog' => ticker(healthy: true),
      'supervisor' => ticker(healthy: false, last_error: StandardError.new('boom')),
      'janitor' => ticker(healthy: false, last_tick_at: nil)
    )

    assert_equal(
      { 'healthy' => false,
        'loops' => [
          { 'name' => 'watchdog', 'healthy' => true, 'last_tick_at' => '2026-11-30T10:00:00Z', 'last_error' => nil },
          { 'name' => 'supervisor', 'healthy' => false, 'last_tick_at' => '2026-11-30T10:00:00Z', 'last_error' => 'boom' },
          { 'name' => 'janitor', 'healthy' => false, 'last_tick_at' => nil, 'last_error' => nil }
        ] },
      health.to_h
    )
  end
end
