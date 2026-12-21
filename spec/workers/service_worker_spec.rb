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
class Service; end unless defined?(Service)
require 'mkit/workers/service_worker'

describe MKIt::ServiceWorker do
  let(:worker) { described_class.new }
  let(:service) { mock('service') }

  def job(topic)
    stub(topic: topic, service_id: 7)
  end

  it 'replaces the pods of the service on rollout_service' do
    assert_includes worker.topics, 'rollout_service'
    Service.stubs(:find).with(7).returns(service)
    service.expects(:rollout!)
    worker.do_the(job(:rollout_service))
  end

  it 'scales the service on scale_service' do
    assert_includes worker.topics, 'scale_service'
    Service.stubs(:find).with(7).returns(service)
    service.expects(:scale!).with(replicas: 4)
    worker.do_the(stub(topic: :scale_service, service_id: 7, data: { 'replicas' => 4 }))
  end

  it 'tells who asked, when the job says it' do
    Service.stubs(:find).with(7).returns(service)
    service.expects(:scale!).with(replicas: 4, source: 'hpa')
    worker.do_the(stub(topic: :scale_service, service_id: 7, data: { 'replicas' => 4, 'source' => 'hpa' }))
  end

  it 'passes the bounds the job has' do
    Service.stubs(:find).with(7).returns(service)
    service.expects(:scale!).with(min_replicas: 2, max_replicas: 6)
    worker.do_the(stub(topic: :scale_service, service_id: 7, data: { 'min_replicas' => 2, 'max_replicas' => 6 }))
  end
end
