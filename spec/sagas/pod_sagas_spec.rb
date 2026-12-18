# frozen_string_literal: true

require 'spec_helper'
require 'mkit/sagas/asaga'

# minimal collaborators, the real ones need the whole application
module MKIt
  module System
    def self.[](_name)
      @job_manager ||= Object.new.tap { |o| o.define_singleton_method(:register_worker) { |*_| } }
    end
  end
end
require 'mkit/sagas/create_pod_saga'
require 'mkit/sagas/destroy_pod_saga'
require 'mkit/sagas/retire_pod_saga'

# the sagas only start the workflow that does the work
describe 'pod sagas' do
  let(:engine) { mock('engine') }
  let(:job) { stub(topic: 'x', service_id: 3, data: { 'pod_name' => 'p1' }) }

  describe MKIt::CreatePodSaga do
    it 'listens to create_pod_saga' do
      assert_equal ['create_pod_saga'], described_class.new(engine: engine).topics
    end

    it 'starts the create_pod workflow for the pod' do
      engine.expects(:start).with('create_pod', { 'pod_name' => 'p1' }, service_id: 3)
      described_class.new(engine: engine).do_the(job)
    end
  end

  describe MKIt::DestroyPodSaga do
    it 'listens to destroy_pod_saga' do
      assert_equal ['destroy_pod_saga'], described_class.new(engine: engine).topics
    end

    it 'starts the destroy_pod workflow for the pod' do
      engine.expects(:start).with('destroy_pod', { 'pod_name' => 'p1' }, service_id: 3)
      described_class.new(engine: engine).do_the(job)
    end

    it 'hands over the time the pod had to exit' do
      job = stub(topic: 'x', service_id: 3, data: { 'pod_name' => 'p1', 'termination_grace_seconds' => 9 })
      engine.expects(:start).with('destroy_pod', { 'pod_name' => 'p1', 'termination_grace_seconds' => 9 }, service_id: 3)
      described_class.new(engine: engine).do_the(job)
    end
  end

  describe MKIt::RetirePodSaga do
    it 'listens to retire_pod_saga' do
      assert_equal ['retire_pod_saga'], described_class.new(engine: engine).topics
    end

    it 'starts the retire_pod workflow for the old pod' do
      job = stub(topic: 'x', service_id: 3, data: { 'old_pod_id' => 7 })
      engine.expects(:start).with('retire_pod', { 'old_pod_id' => 7, 'service_id' => 3 }, service_id: 3)
      described_class.new(engine: engine).do_the(job)
    end
  end
end
