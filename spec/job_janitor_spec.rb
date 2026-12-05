# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/mkit_job'
require 'mkit/job_janitor'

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

describe MKIt::JobJanitor do
  let(:now) { Time.utc(2026, 12, 5, 12) }
  let(:running) { [] }
  let(:manager) { stub(running: running) }
  let(:janitor) { described_class.new(manager: manager, interval: 0.01, grace: 60, clock: -> { now }) }

  def processing(service_id, age)
    MkitJob.create!(topic: 'a', service_id: service_id, status: 'PROCESSING', updated_at: now - age)
  end

  before { MkitJob.delete_all }

  describe '#recover' do
    it 'puts back in the queue a job that is processing and nobody runs, counting the attempt' do
      job = processing(1, 120)

      assert_equal 1, janitor.recover
      assert_equal 'READY', job.reload.status
      assert_equal '1', job.retries
    end

    it 'leaves alone a job the manager is running, however long it takes' do
      job = processing(1, 3600)
      running << job.id
      janitor.recover

      assert_equal 'PROCESSING', job.reload.status
    end

    it 'leaves alone a job claimed a moment ago: the manager has not noted it yet' do
      job = processing(1, 5)
      janitor.recover

      assert_equal 'PROCESSING', job.reload.status
    end

    it 'gives up on a job that keeps coming back' do
      job = processing(1, 120)
      job.update_columns(retries: '3')
      janitor.recover

      assert_equal 'FAILED', job.reload.status
    end

    it 'leaves the jobs that are not processing alone' do
      ready = MkitJob.publish(topic: 'a', service_id: 1)
      janitor.recover

      assert_equal 'READY', ready.reload.status
    end
  end

  it 'has a loop of its own, seen in the health of the daemon' do
    assert_equal 'job janitor', janitor.ticker.name
  end
end
