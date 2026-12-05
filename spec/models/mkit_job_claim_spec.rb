# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/mkit_job'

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

# the jobs of a service run one at a time and in the order they were published; the services do not wait for each
# other; what belongs to no service is one more line of its own
describe MkitJob do
  before { described_class.delete_all }

  def publish(topic, service_id = nil)
    described_class.publish(topic: topic, service_id: service_id)
  end

  describe '.claim' do
    it 'takes the oldest job and marks it as being processed' do
      first = publish(:a, 1)
      publish(:b, 1)

      claimed = described_class.claim

      assert_equal first.id, claimed.id
      assert_equal 'PROCESSING', claimed.reload.status
    end

    it 'answers nothing when there is nothing to do' do
      assert_nil described_class.claim
    end

    it 'does not hand the next job of a service while one of that service is being processed' do
      publish(:a, 1)
      publish(:b, 1)
      described_class.claim

      assert_nil described_class.claim
    end

    it 'hands the next one of the service when the previous is done, in order' do
      ids = Array.new(3) { |i| publish("t#{i}", 1).id }
      claimed = []
      3.times do
        job = described_class.claim
        claimed << job.id
        job.done!
      end

      assert_equal ids, claimed
    end

    it 'does not make a service wait for another: another service goes on while one is busy' do
      publish(:a, 1)
      publish(:b, 1)
      other = publish(:c, 2)
      described_class.claim

      assert_equal other.id, described_class.claim.id
    end

    it 'takes the jobs of two services together, and one of each at a time' do
      publish(:a, 1)
      publish(:b, 1)
      publish(:c, 2)
      publish(:d, 2)
      claimed = Array.new(4) { described_class.claim }.compact

      assert_equal [1, 2], claimed.map { |j| j.service_id.to_i }.sort
    end

    it 'does not let a job that failed hold the service: the next one goes on' do
      failed = publish(:a, 1)
      failed.error!
      second = publish(:b, 1)

      assert_equal second.id, described_class.claim.id
    end

    it 'treats the jobs without a service as one line, which does not hold the services' do
      publish(:a)
      publish(:b)
      with_service = publish(:c, 7)
      global = described_class.claim

      assert_nil global.service_id
      assert_equal with_service.id, described_class.claim.id
      assert_nil described_class.claim # the second global one waits for the first
    end

    it 'does not hand a job twice' do
      publish(:a, 1)
      first = described_class.claim

      assert_nil described_class.claim
      refute_nil first
    end
  end

  describe '.on_published' do
    after { described_class.on_published(nil) }

    it 'tells the listener when a job is published, once the job is saved' do
      seen = []
      described_class.on_published { seen << described_class.count }
      publish(:a, 1)

      assert_equal [1], seen
    end

    it 'does not tell it for what changes later' do
      job = publish(:a, 1)
      calls = 0
      described_class.on_published { calls += 1 }
      job.update!(status: 'FAILED')

      assert_equal 0, calls
    end

    it 'does not break the publication when the listener fails' do
      described_class.on_published { raise 'boom' }

      assert_equal 'READY', publish(:a, 1).status
    end
  end

  describe '.recover_interrupted' do
    it 'puts the jobs that were being processed when the daemon died back in the queue, counting the attempt' do
      job = publish(:a, 1)
      described_class.claim

      assert_equal 1, described_class.recover_interrupted
      assert_equal 'READY', job.reload.status
      assert_equal '1', job.retries
    end

    it 'gives up on a job that already came back too often: it may be what kills the daemon' do
      job = publish(:a, 1)
      job.update!(status: 'PROCESSING', retries: '3')
      described_class.recover_interrupted(max: 3)

      assert_equal 'FAILED', job.reload.status
    end

    it 'leaves alone the jobs that are being run now (except)' do
      running = publish(:a, 1)
      left = publish(:b, 2)
      described_class.claim
      described_class.claim

      assert_equal 1, described_class.recover_interrupted(except: [running.id])
      assert_equal 'PROCESSING', running.reload.status
      assert_equal 'READY', left.reload.status
    end

    it 'leaves alone the jobs claimed since the moment given (before)' do
      old = publish(:a, 1)
      recent = publish(:b, 2)
      old.update!(status: 'PROCESSING', updated_at: Time.now - 120)
      recent.update!(status: 'PROCESSING', updated_at: Time.now)

      assert_equal 1, described_class.recover_interrupted(before: Time.now - 60)
      assert_equal 'READY', old.reload.status
      assert_equal 'PROCESSING', recent.reload.status
    end

    it 'leaves the others alone' do
      ready = publish(:a, 1)
      described_class.recover_interrupted

      assert_equal 'READY', ready.reload.status
    end
  end
end
