# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/container/registry'
require 'mkit/container/spec'
require 'mkit/workflow/definition'
require 'mkit/workflow/pod_workflows'

class Pod; end unless defined?(Pod)

describe 'pod workflows' do
  let(:containers) { mock('containers') }
  let(:context) { { 'pod_name' => 'p1' } }

  def run_all(flow)
    flow.steps.each { |step| flow.run_step(step, context) }
  end

  describe MKIt::Workflow::CreatePodWorkflow do
    let(:flow) { described_class.new(containers: containers) }

    it 'is named create_pod' do
      assert_equal 'create_pod', flow.name
    end

    it 'runs the pod container spec' do
      spec = MKIt::Container::Spec.new(name: 'p1', service: OpenStruct.new(image: 'nginx'))
      Pod.stubs(:find_by_name).with('p1').returns(stub(container_spec: spec))
      containers.expects(:run).with(spec)
      run_all(flow)
    end

    it 'logs why the container could not be started and lets the step fail' do
      spec = MKIt::Container::Spec.new(name: 'p1', service: OpenStruct.new(image: 'nginx:9'))
      Pod.stubs(:find_by_name).with('p1').returns(stub(container_spec: spec))
      containers.stubs(:run).raises(MKIt::Container::Error.new('image not found', status: 404))
      MKItLogger.expects(:error).with(all_of(includes('pod p1 (nginx:9) could not be started'),
                                             includes('image not found'), includes('(status 404)')))
      assert_raises(MKIt::Container::Error) { run_all(flow) }
    end

    it 'removes the container when it has to be undone' do
      containers.expects(:remove).with('p1')
      flow.undo_step(flow.steps.first, context)
    end
  end

  describe MKIt::Workflow::DestroyPodWorkflow do
    let(:flow) { described_class.new(containers: containers) }

    it 'is named destroy_pod' do
      assert_equal 'destroy_pod', flow.name
    end

    it 'removes the container' do
      containers.expects(:remove).with('p1')
      run_all(flow)
    end

    it 'swallows runtime errors so the pod can be destroyed anyway' do
      containers.stubs(:remove).raises(MKIt::Container::Error, 'gone')
      run_all(flow)
    end
  end
end
