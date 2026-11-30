# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/workers/aworker'

# minimal collaborators, the real ones need the whole application
module MKIt
  module System
    def self.[](_name)
      @job_manager ||= Object.new.tap { |o| o.define_singleton_method(:register_worker) { |*_| } }
    end
  end
end
require 'mkit/workers/workflow_worker'

describe MKIt::WorkflowWorker do
  let(:engine) { mock('engine') }
  let(:worker) { described_class.new(engine: engine) }

  def job(topic, data)
    OpenStruct.new(topic: topic, data: data)
  end

  it 'listens to workflow_run and workflow_signal' do
    assert_equal %w[workflow_run workflow_signal], worker.topics
  end

  it 'advances the workflow of a workflow_run job' do
    engine.expects(:advance).with(12)
    worker.do_the(job('workflow_run', 'workflow_id' => 12))
  end

  it 'signals the event of a workflow_signal job' do
    engine.expects(:signal).with('pod_ready', '5').returns(1)
    worker.do_the(job('workflow_signal', 'event' => 'pod_ready', 'key' => '5'))
  end
end
