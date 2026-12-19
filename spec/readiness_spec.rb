# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/readiness'

describe MKIt::Readiness do
  let(:since) { Time.utc(2026, 12, 19, 10, 0, 0) }

  def runtime(up:, error: nil)
    stub(up?: up, since: since, last_error: error)
  end

  it 'is ready when the runtime answers' do
    readiness = described_class.new(runtime: runtime(up: true))

    assert readiness.ready?
    assert_equal({ 'ready' => true, 'checks' => [{ 'name' => 'runtime', 'ok' => true, 'since' => '2026-12-19T10:00:00Z',
                                                 'error' => nil }] }, readiness.to_h)
  end

  it 'is not ready without the runtime, and says why' do
    readiness = described_class.new(runtime: runtime(up: false, error: StandardError.new('cannot reach socket')))

    refute readiness.ready?
    assert_equal 'cannot reach socket', readiness.to_h['checks'].first['error']
  end

  it 'prints a line per check' do
    text = described_class.new(runtime: runtime(up: false, error: StandardError.new('gone'))).to_s

    assert_match(/runtime\s+DOWN\s+since 2026-12-19T10:00:00Z \(gone\)/, text)
  end

  it 'reads the runtime from the system registry' do
    health = runtime(up: true)

    assert described_class.of({ runtime_health: health }).ready?
  end
end
