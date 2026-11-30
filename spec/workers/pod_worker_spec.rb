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
class Pod; end unless defined?(Pod)
class Service; end unless defined?(Service)
class MkitJob; end unless defined?(MkitJob)
require 'mkit/workers/pod_worker'

describe MKIt::PodWorker do
  let(:worker) { described_class.new }
  let(:pod) { mock('pod') }

  def job(topic)
    stub(topic: topic, service_id: 1, pod_id: 5)
  end

  it 'listens to restart_pod' do
    assert_includes worker.topics, 'restart_pod'
  end

  it 'restarts the pod on restart_pod' do
    Pod.stubs(:find).with(5).returns(pod)
    pod.expects(:restart)
    worker.do_the(job(:restart_pod))
  end

  it 'halts the pod on halt_pod (the supervisor starts it again)' do
    assert_includes worker.topics, 'halt_pod'
    Pod.stubs(:find).with(5).returns(pod)
    pod.expects(:halt)
    worker.do_the(job(:halt_pod))
  end

  describe 'pod_ip_updated' do
    before do
      Pod.stubs(:find).with(5).returns(pod)
      Service.stubs(:exists?).with(1).returns(true)
    end

    it 'asks for a new proxy config' do
      pod.stubs(:ready?).returns(false)
      MkitJob.expects(:publish).with(topic: :update_proxy_config, service_id: 1)
      worker.do_the(job(:pod_ip_updated))
    end

    it 'tells the workflows waiting for the pod that it is ready' do
      pod.stubs(:ready?).returns(true)
      MkitJob.stubs(:publish).with(has_entry(topic: :update_proxy_config))
      MkitJob.expects(:publish).with(topic: :workflow_signal, data: { 'event' => 'pod_ready', 'key' => '5' })
      worker.do_the(job(:pod_ip_updated))
    end

    it 'does not signal a pod that is not ready' do
      pod.stubs(:ready?).returns(false)
      MkitJob.stubs(:publish)
      MkitJob.expects(:publish).with(has_entry(topic: :workflow_signal)).never
      worker.do_the(job(:pod_ip_updated))
    end
  end
end
