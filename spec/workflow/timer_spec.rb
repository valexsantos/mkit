# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/workflow/timer'

describe MKIt::Workflow::Timer do
  let(:engine) { mock('engine') }

  before do
    engine.stubs(:retry_due).returns([])
    engine.stubs(:wake_due).returns([])
  end

  it 'asks the engine to expire the workflows that waited too long, over and over' do
    calls = Queue.new
    engine.stubs(:expire).with { calls << :expire }.returns([])
    timer = described_class.new(engine: engine, interval: 0.01)
    timer.start
    Timeout.timeout(2) { 3.times { calls.pop } }
    timer.stop
  end

  it 'also wakes the pauses that are over' do
    calls = Queue.new
    engine.stubs(:expire).returns([])
    engine.stubs(:wake_due).with { calls << :wake_due }.returns([])
    timer = described_class.new(engine: engine, interval: 0.01)
    timer.start
    Timeout.timeout(2) { 2.times { calls.pop } }
    timer.stop
  end

  it 'also wakes the retries that are due' do
    calls = Queue.new
    engine.stubs(:expire).returns([])
    engine.stubs(:retry_due).with { calls << :retry_due }.returns([])
    timer = described_class.new(engine: engine, interval: 0.01)
    timer.start
    Timeout.timeout(2) { 2.times { calls.pop } }
    timer.stop
  end

  it 'keeps going when the engine fails' do
    calls = Queue.new
    engine.stubs(:expire).with { calls << :expire }.raises(StandardError, 'db locked')
    timer = described_class.new(engine: engine, interval: 0.01)
    timer.start
    Timeout.timeout(2) { 2.times { calls.pop } }
    timer.stop
  end

  it 'does nothing while the daemon is not ready: a workflow that waited for a runtime that was away did not time out' do
    engine.expects(:expire).never
    engine.expects(:retry_due).never
    engine.expects(:wake_due).never
    described_class.new(engine: engine, interval: 0.01, ready: -> { false }).ticker.tick
  end
end
