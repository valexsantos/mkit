# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/mkit_job'

ActiveRecord::Schema.define do
  create_table :mkit_jobs, force: true do |t|
    t.string :topic
    t.string :status
    t.integer :service_id
    t.integer :pod_id
    t.text :payload
  end
end

describe MkitJob do
  it 'gives back the data it was published with' do
    job = described_class.publish(topic: :workflow_run, data: { 'workflow_id' => 3 })
    assert_equal({ 'workflow_id' => 3 }, described_class.find(job.id).data)
  end

  it 'has empty data when it was published without any (rollout_next only needs its service)' do
    job = described_class.publish(topic: :rollout_next, service_id: 4)
    assert_equal({}, described_class.find(job.id).data)
  end

  describe '.pending?' do
    before { described_class.delete_all }

    it 'is true while a job of that topic and service waits or is processed' do
      described_class.publish(topic: :rollout_next, service_id: 1)
      assert described_class.pending?(:rollout_next, 1)

      described_class.delete_all
      described_class.publish(topic: :rollout_next, service_id: 1).update!(status: 'PROCESSING')
      assert described_class.pending?(:rollout_next, 1)
    end

    it 'is false for a job that failed, of another topic or of another service' do
      described_class.publish(topic: :rollout_next, service_id: 1).update!(status: 'FAILED')
      described_class.publish(topic: :start_service, service_id: 1)
      described_class.publish(topic: :rollout_next, service_id: 2)

      refute described_class.pending?(:rollout_next, 1)
    end
  end

  describe '.leaving_pod_ids' do
    before { described_class.delete_all }

    it 'gives the old pods of the replacements and retirements of the service that wait or run' do
      described_class.publish(topic: :replace_pod_saga, service_id: 1, data: { pod_name: 'n', old_pod_id: 7 })
      described_class.publish(topic: :retire_pod_saga, service_id: 1, data: { old_pod_id: 8 })

      assert_equal [7, 8], described_class.leaving_pod_ids(1).sort
    end

    it 'leaves out other services, other topics and the jobs that failed' do
      described_class.publish(topic: :replace_pod_saga, service_id: 2, data: { old_pod_id: 9 })
      described_class.publish(topic: :create_pod_saga, service_id: 1, data: { pod_name: 'x' })
      described_class.publish(topic: :retire_pod_saga, service_id: 1, data: { old_pod_id: 5 }).update!(status: 'FAILED')

      assert_equal [], described_class.leaving_pod_ids(1)
    end
  end
end
