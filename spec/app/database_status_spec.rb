# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/app/helpers/database_status'

# what the overview says of the database: where it is, how big, what it holds, and whether it survives a reboot
describe MKIt::DatabaseStatus do
  NOW_DB = Time.utc(2026, 12, 5, 12, 0, 0)
  SIZES = { '/var/lib/mkit/development.sqlite' => 4096, '/var/lib/mkit/development.sqlite-wal' => 1024 }.freeze

  def status(config: { 'adapter' => 'sqlite3', 'database' => '/var/lib/mkit/development.sqlite' }, **over)
    described_class.new(**{
      config: config, journal_mode: -> { 'wal' }, size: ->(path) { SIZES[path] },
      jobs: -> { { 'READY' => 1, 'PROCESSING' => 2 } }, oldest_processing: -> { NOW_DB - 90 },
      runs: -> { { 'RUNNING' => 1, 'COMPLETED' => 7 } }, now: -> { NOW_DB }
    }.merge(over)).to_h
  end

  it 'says where the file is, how big it is (and its journal) and how it writes' do
    h = status

    assert_equal ['sqlite3', '/var/lib/mkit/development.sqlite', 4096, 1024, 'wal'],
                 h.values_at('adapter', 'path', 'bytes', 'wal_bytes', 'journal_mode')
  end

  it 'counts the jobs by status and the workflow runs by status' do
    h = status

    assert_equal({ 'READY' => 1, 'PROCESSING' => 2 }, h['jobs'])
    assert_equal({ 'RUNNING' => 1, 'COMPLETED' => 7 }, h['workflow_runs'])
  end

  it 'says for how long the oldest job has been processing' do
    assert_equal 90, status['oldest_processing_seconds']
    assert_nil status(oldest_processing: -> {})['oldest_processing_seconds']
  end

  describe 'a file that does not survive a reboot' do
    %w[/tmp/development.sqlite /var/tmp/x.sqlite /dev/shm/x.sqlite /private/tmp/x.sqlite :memory:].each do |path|
      it "knows #{path} is volatile" do
        assert_equal true, status(config: { 'adapter' => 'sqlite3', 'database' => path })['volatile']
      end
    end

    it 'does not say it of a file that stays' do
      assert_equal false, status['volatile']
      assert_equal false, status(config: { 'adapter' => 'sqlite3', 'database' => '/tmpfiles/x.sqlite' })['volatile']
    end
  end

  it 'says nothing of a file for a database that is not one' do
    h = status(config: { 'adapter' => 'postgresql', 'database' => 'mkit' }, journal_mode: -> { raise 'not asked' })

    assert_equal ['postgresql', nil, nil, nil, nil, false],
                 h.values_at('adapter', 'path', 'bytes', 'wal_bytes', 'journal_mode', 'volatile')
  end

  it 'does not fail when something cannot be read: it says it does not know' do
    boom = -> { raise 'database is locked' }
    h = status(jobs: boom, runs: boom, journal_mode: boom, oldest_processing: boom)

    assert_equal [nil, nil, nil, nil], h.values_at('jobs', 'workflow_runs', 'journal_mode', 'oldest_processing_seconds')
    assert_equal '/var/lib/mkit/development.sqlite', h['path']
  end
end
