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
end
