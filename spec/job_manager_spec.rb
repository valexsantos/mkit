# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'support/logger'
require 'active_record'
require 'mkit/config/initializers/003_custom_exceptions'

# the manager runs its jobs in threads of its own, and each thread has its own connection: a file, not memory
DB_DIR = Dir.mktmpdir('mkit-jobs')
ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: File.join(DB_DIR, 'jobs.sqlite3'), timeout: 5000)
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

    def do_the(job)
      @gates[job.topic]&.pop
      raise 'boom' if @fail_on.include?(job.topic)

      @ran << [job.topic, job.service_id]
    end
  end

  let(:worker) { RecordingWorker.new }

  def manager(threads: 2, interval: 60)
    @manager = described_class.new(settings: MKIt::Jobs.settings('threads' => threads, 'interval' => interval))
    %w[first second third slow boom orphan].each { |topic| @manager.register_worker(worker, [topic]) }
    @manager
  end

  def publish(topic, service_id = nil)
    MkitJob.publish(topic: topic, service_id: service_id)
  end

  def ran(count)
    Timeout.timeout(5) { Array.new(count) { worker.ran.pop } }
  end

  before { MkitJob.delete_all }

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

  it 'has one ticker for each thread, for the health of the daemon' do
    assert_equal ['job manager 1', 'job manager 2'], manager(threads: 2).tickers.map(&:name)
  end
end
