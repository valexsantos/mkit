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

class Service; end unless defined?(Service)

describe MKIt::WorkflowWorker do
  let(:engine) { mock('engine') }
  let(:worker) { described_class.new(engine: engine) }

  def job(topic, data)
    stub(topic: topic, data: data)
  end

  it 'listens to workflow_run, workflow_signal, rollout_next and cancel_rollout' do
    assert_equal %w[workflow_run workflow_signal rollout_next cancel_rollout], worker.topics
  end

  it 'cancels the replacements in progress of the service of a cancel_rollout job' do
    engine.expects(:cancel).with('replace_pod', service_id: 4).returns([])
    worker.do_the(stub(topic: 'cancel_rollout', data: nil, service_id: 4))
  end

  it 'advances the workflow of a workflow_run job' do
    engine.expects(:advance).with(12)
    worker.do_the(job('workflow_run', 'workflow_id' => 12))
  end

  it 'signals the event of a workflow_signal job' do
    engine.expects(:signal).with('pod_ready', '5').returns(1)
    worker.do_the(job('workflow_signal', 'event' => 'pod_ready', 'key' => '5'))
  end

  it 'continues the rollout of the service of a rollout_next job' do
    service = mock('service')
    service.expects(:rollout_next)
    Service.stubs(:find_by).with(id: 4).returns(service)
    worker.do_the(stub(topic: 'rollout_next', service_id: 4, data: {}))
  end
end
