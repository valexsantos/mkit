# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'support/logger'
require 'active_record'
require 'mkit/config/initializers/003_custom_exceptions'

# the manager runs its jobs in threads of its own, and each thread has its own connection: a file, not memory
DB_DIR = Dir.mktmpdir('mkit-jobs')
require 'mkit/database'
ActiveRecord::Base.establish_connection(
  MKIt::Database.connection_config('adapter' => 'sqlite3', 'database' => File.join(DB_DIR, 'jobs.sqlite3'))
)
ActiveRecord::Migration.verbose = false
require 'mkit/app/model/mkit_job'
require 'mkit/job_manager'
require 'mkit/jobs'

ActiveRecord::Schema.define do
  create_table :mkit_jobs, force: true do |t|
    t.string :topic
    t.string :status
    t.string :service_id
    t.string :pod_id
    t.string :retries
    t.text :payload
    t.timestamp :created_at
    t.timestamp :updated_at
  end
end
Minitest.after_run { FileUtils.rm_rf(DB_DIR) }

# makes the first writes of the outcome of a job fail as a busy database does
module BusyOnOutcome
  def done!
    raise_busy(:done_failures)
    super
  end

  def error!
    raise_busy(:error_failures)
    super
  end

  private

  def raise_busy(counter)
    return unless MkitJob.public_send(counter).to_i.positive?

    MkitJob.public_send("#{counter}=", MkitJob.public_send(counter) - 1)
    raise ActiveRecord::StatementInvalid, 'SQLite3::BusyException: database is locked'
  end
end
MkitJob.prepend(BusyOnOutcome)
class << MkitJob
  attr_accessor :done_failures, :error_failures
end

describe MKIt::JobManager do
  # a worker that records what it ran, and may hold a job until it is released
  class RecordingWorker
    attr_reader :ran

    def initialize
      @ran = Queue.new
      @gates = {}
      @fail_on = []
    end

    def hold(topic)
      @gates[topic] = Queue.new
    end

    def release(topic)
      @gates[topic] << :go
    end

    def fail_on(topic)
      @fail_on << topic
    end

    # the runtime is away the first time the job runs; `going_down` is what happens in that instant (the probes of the
    # daemon would say it a little later, and another thread must not find the runtime up in between)
    def runtime_down_once(topic, &going_down)
      @down_once = topic
      @going_down = going_down
    end

    # while this says so the runtime is away for every job (a thread that read `ready` just before it changed may still
    # claim a job: with the runtime away it goes back, as in the daemon)
    attr_writer :away

    def do_the(job)
      @gates[job.topic]&.pop
      raise MKIt::Container::RuntimeDown, 'cannot reach socket' if @away&.call
      if @down_once == job.topic
        @down_once = nil
        @going_down&.call
        raise MKIt::Container::RuntimeDown, 'cannot reach socket'
      end
      raise 'boom' if @fail_on.include?(job.topic)

      @ran << [job.topic, job.service_id]
    end
  end

  let(:worker) { RecordingWorker.new }

  def manager(threads: 2, interval: 60, **options)
    @manager = described_class.new(settings: MKIt::Jobs.settings('threads' => threads, 'interval' => interval), **options)
    %w[first second third slow boom orphan].each { |topic| @manager.register_worker(worker, [topic]) }
    @manager
  end

  def publish(topic, service_id = nil)
    MkitJob.publish(topic: topic, service_id: service_id)
  end

  def ran(count)
    Timeout.timeout(5) { Array.new(count) { worker.ran.pop } }
  end

  before do
    MkitJob.delete_all
    MkitJob.done_failures = 0
    MkitJob.error_failures = 0
  end

  after do
    @manager&.stop
    MkitJob.on_published(nil)
  end

  it 'runs a job at once when it is published, without waiting for the interval' do
    manager.start
    publish('first', 1)

    assert_equal [['first', '1']], ran(1)
  end

  it 'removes a job it ran' do
    manager.start
    publish('first', 1)
    ran(1)
    Timeout.timeout(2) { sleep 0.01 until MkitJob.count.zero? }

    assert_equal 0, MkitJob.count
  end

  it 'runs the jobs of a service in the order they were published' do
    manager(threads: 3).start
    %w[first second third].each { |topic| publish(topic, 1) }

    assert_equal %w[first second third], ran(3).map(&:first)
  end

  it 'does not run two jobs of a service together, and does not make the other services wait' do
    worker.hold('slow')
    manager(threads: 3).start
    publish('slow', 1)
    publish('first', 1) # waits for the slow one: same service
    publish('second', 2) # does not wait: another service

    assert_equal [['second', '2']], ran(1)
    assert_equal 'READY', MkitJob.find_by(topic: 'first').status
    worker.release('slow')

    assert_equal [%w[slow 1], %w[first 1]], ran(2)
  end

  it 'marks a job whose worker raises as failed and goes on with the others' do
    worker.fail_on('boom')
    manager.start
    publish('boom', 1)
    publish('first', 1)

    assert_equal [['first', '1']], ran(1)
    assert_equal 'FAILED', MkitJob.find_by(topic: 'boom').status
  end

  it 'does not stop for a topic nobody listens to' do
    manager.start
    publish('nobody', 1)
    publish('first', 1)

    assert_equal [['first', '1']], ran(1)
  end

  it 'takes up the jobs that were being processed when the daemon died' do
    orphan = publish('orphan', 1)
    orphan.update!(status: 'PROCESSING')
    manager.start

    assert_equal [['orphan', '1']], ran(1)
  end

  it 'tells the jobs it is running, and only while it runs them' do
    worker.hold('slow')
    manager.start
    job = publish('slow', 1)
    Timeout.timeout(5) { sleep 0.01 until @manager.running.include?(job.id) }
    worker.release('slow')
    ran(1)
    Timeout.timeout(5) { sleep 0.01 until @manager.running.empty? }

    assert_empty @manager.running
  end

  describe 'when the database is busy as the outcome of a job is written' do
    # a job left PROCESSING holds its service for good: the write is tried again
    before { MkitJob.done_failures = 0 }

    it 'tries again to remove a job that ran, until it can' do
      MkitJob.done_failures = 2
      manager.start
      publish('first', 1)
      ran(1)
      Timeout.timeout(10) { sleep 0.05 until MkitJob.count.zero? }

      assert_equal 0, MkitJob.done_failures
    end

    it 'tries again to mark as failed a job whose worker raised' do
      worker.fail_on('boom')
      MkitJob.error_failures = 2
      manager.start
      publish('boom', 1)
      Timeout.timeout(10) { sleep 0.05 until MkitJob.where(status: 'FAILED').any? }

      assert_equal 0, MkitJob.error_failures
    end
  end

  it 'has one ticker for each thread, for the health of the daemon' do
    assert_equal ['job manager 1', 'job manager 2'], manager(threads: 2).tickers.map(&:name)
  end

  describe 'without the runtime' do
    let(:ready) { [false] }

    it 'does not run any job while the daemon is not ready, and runs them in order when it is' do
      manager(ready: -> { ready.first }).start
      publish('first', 1)
      publish('second', 1)
      sleep 0.3

      assert_empty worker.ran
      assert_equal %w[READY READY], MkitJob.order(:id).map(&:status)

      ready[0] = true
      @manager.wake
      assert_equal [['first', '1'], ['second', '1']], ran(2)
    end

    it 'puts a job back in the queue, without counting an attempt, when the runtime goes away while it runs' do
      worker.runtime_down_once('first') { ready[0] = false }
      worker.away = -> { !ready.first }
      asked = Queue.new
      ready[0] = true
      manager(ready: -> { ready.first }, on_runtime_down: -> { asked << :probe }).start
      publish('first', 1)

      Timeout.timeout(5) { asked.pop }
      Timeout.timeout(2) { sleep 0.01 until MkitJob.where(topic: 'first').pluck(:status) == ['READY'] }
      assert_nil MkitJob.find_by(topic: 'first').retries

      ready[0] = true
      @manager.wake
      assert_equal [['first', '1']], ran(1)
    end

    it 'does not fail the job: FAILED is for a job that failed, not for one that could not run' do
      worker.runtime_down_once('first') { ready[0] = false }
      worker.away = -> { !ready.first }
      ready[0] = true
      manager(ready: -> { ready.first }).start
      publish('first', 1)
      sleep 0.4

      refute_includes MkitJob.pluck(:status), 'FAILED'
    end
  end
end
