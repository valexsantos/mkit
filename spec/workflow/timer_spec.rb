# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/workflow/timer'

describe MKIt::Workflow::Timer do
  let(:engine) { mock('engine') }

  it 'asks the engine to expire the workflows that waited too long, over and over' do
    calls = Queue.new
    engine.stubs(:expire).with { calls << :expire }.returns([])
    timer = described_class.new(engine: engine, interval: 0.01)
    timer.start
    Timeout.timeout(2) { 3.times { calls.pop } }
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
end
