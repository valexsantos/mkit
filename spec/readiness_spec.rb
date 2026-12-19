# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/readiness'

describe MKIt::Readiness do
  let(:since) { Time.utc(2026, 12, 19, 10, 0, 0) }

  def runtime(up:, error: nil, reconciled: up)
    stub(up?: up, since: since, last_error: error, reconciled?: reconciled)
  end

  it 'is ready when the runtime answers' do
    readiness = described_class.new(runtime: runtime(up: true))

    assert readiness.ready?
    assert_equal %w[runtime pods], readiness.to_h['checks'].map { |c| c['name'] }
    assert_equal({ 'name' => 'runtime', 'ok' => true, 'since' => '2026-12-19T10:00:00Z', 'error' => nil },
                 readiness.to_h['checks'].first)
  end

  it 'is not ready without the runtime, and says why' do
    readiness = described_class.new(runtime: runtime(up: false, error: StandardError.new('cannot reach socket')))

    refute readiness.ready?
    assert_equal 'cannot reach socket', readiness.to_h['checks'].first['error']
  end

  it 'is not ready while the pods were not brought in line with the runtime, even if it answers' do
    readiness = described_class.new(runtime: runtime(up: true, reconciled: false))

    refute readiness.ready?
    assert_equal %w[pods], readiness.to_h['checks'].reject { |c| c['ok'] }.map { |c| c['name'] }
  end

  it 'prints a line per check' do
    text = described_class.new(runtime: runtime(up: false, error: StandardError.new('gone'))).to_s

    assert_match(/runtime\s+DOWN\s+since 2026-12-19T10:00:00Z \(gone\)/, text)
  end

  it 'reads the runtime from the system registry' do
    health = runtime(up: true)

    assert described_class.of({ runtime_health: health }).ready?
  end

  describe 'when requests wait' do
    it 'counts the requests in the queue only while it is not ready' do
      away = described_class.new(runtime: runtime(up: false), waiting: -> { 3 })
      ready = described_class.new(runtime: runtime(up: true), waiting: -> { 3 })

      assert_equal 3, away.to_h['waiting']
      assert_equal 0, ready.to_h['waiting']
      assert_match(/3 request\(s\) waiting/, away.to_s)
    end

    it 'has a notice for what shows the pods only while it is not ready' do
      assert_nil described_class.new(runtime: runtime(up: true)).notice
      assert_match(/state below is unknown\. 3 request\(s\) waiting/,
                   described_class.new(runtime: runtime(up: false), waiting: -> { 3 }).notice)
    end
  end
end
