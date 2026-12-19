# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/container/registry'
require 'mkit/container/spec'
require 'mkit/workflow/definition'
require 'mkit/workflow/pod_workflows'

class Pod; RUNNING = 'running'; end unless defined?(Pod)
class MkitJob; end unless defined?(MkitJob)
class Service; end unless defined?(Service)

describe 'pod workflows' do
  let(:containers) { mock('containers') }
  let(:networks) { stub('networks', exists?: true) }
  let(:context) { { 'pod_name' => 'p1' } }

  def run_all(flow)
    flow.steps.each { |step| flow.run_step(step, context) }
  end

  describe MKIt::Workflow::CreatePodWorkflow do
    let(:flow) { described_class.new(containers: containers, networks: networks) }

    before { containers.stubs(:find).with('p1').returns(nil) }

    def spec_for_p1
      MKIt::Container::Spec.new(name: 'p1', service: stub(image: 'nginx', pods_network: 'mkit'))
    end

    it 'is named create_pod' do
      assert_equal 'create_pod', flow.name
    end

    it 'runs the pod container spec' do
      spec = MKIt::Container::Spec.new(name: 'p1', service: stub(image: 'nginx', pods_network: 'mkit'))
      Pod.stubs(:find_by_name).with('p1').returns(stub(container_spec: spec, want: true, creation_error: nil))
      containers.expects(:run).with(spec)
      run_all(flow)
    end

    it 'creates the network of the service first when it is not there (the runtime may be a new one)' do
      spec = MKIt::Container::Spec.new(name: 'p1', service: stub(image: 'nginx', pods_network: 'mkit'))
      Pod.stubs(:find_by_name).with('p1').returns(stub(container_spec: spec, want: true, creation_error: nil))
      networks.stubs(:exists?).with('mkit').returns(false)
      order = sequence('create')
      networks.expects(:create).with('mkit').in_sequence(order)
      containers.expects(:run).with(spec).in_sequence(order)
      run_all(flow)
    end

    it 'leaves the network alone when it is there' do
      spec = MKIt::Container::Spec.new(name: 'p1', service: stub(image: 'nginx', pods_network: 'mkit'))
      Pod.stubs(:find_by_name).with('p1').returns(stub(container_spec: spec, want: true, creation_error: nil))
      networks.expects(:create).never
      containers.stubs(:run)
      run_all(flow)
    end

    it 'does not touch the network of a container that already exists: it is only started' do
      containers.stubs(:find).with('p1').returns(stub)
      Pod.stubs(:find_by_name).with('p1').returns(stub(want: true, creation_error: nil))
      networks.expects(:exists?).never
      containers.expects(:start).with('p1')
      run_all(flow)
    end

    it 'wants the pod running once its container runs' do
      spec = MKIt::Container::Spec.new(name: 'p1', service: stub(image: 'nginx', pods_network: 'mkit'))
      pod = stub(container_spec: spec, creation_error: nil)
      Pod.stubs(:find_by_name).with('p1').returns(pod)
      containers.stubs(:run)
      pod.expects(:want).with('running')
      run_all(flow)
    end

    it 'logs why the container could not be started and lets the step fail' do
      spec = MKIt::Container::Spec.new(name: 'p1', service: stub(image: 'nginx:9', pods_network: 'mkit'))
      pod = stub(container_spec: spec, creation_error: nil)
      pod.expects(:want).never
      Pod.stubs(:find_by_name).with('p1').returns(pod)
      containers.stubs(:run).raises(MKIt::Container::Error.new('image not found', status: 404))
      MKItLogger.expects(:error).with(all_of(includes('pod p1 (nginx:9) could not be started'),
                                             includes('image not found'), includes('(status 404)')))
      assert_raises(MKIt::Container::Error) { run_all(flow) }
    end

    it 'removes the container when it has to be undone' do
      containers.expects(:remove).with('p1')
      flow.undo_step(flow.steps.first, context)
    end

    it 'forgets an earlier creation error once the container runs' do
      pod = stub(container_spec: spec_for_p1, want: true, creation_error: 'old')
      Pod.stubs(:find_by_name).with('p1').returns(pod)
      containers.stubs(:run)
      pod.expects(:update).with(creation_error: nil)
      run_all(flow)
    end

    it 'records why the creation failed in the pod' do
      pod = mock('pod')
      Pod.stubs(:find_by_name).with('p1').returns(pod)
      pod.expects(:update).with(creation_error: 'image not found')
      flow.failed(context, MKIt::Container::Error.new('image not found'))
    end

    it 'records a vault that could not be read as the cause, and logs it, with no value' do
      pod = stub(container_spec: spec_for_p1, creation_error: nil)
      Pod.stubs(:find_by_name).with('p1').returns(pod)
      cause = MKIt::Vault::Error.new("vault 'mkit': the token cannot read secret/db (403) (variable DB_PASS)")
      containers.stubs(:run).raises(cause)
      MKItLogger.expects(:error).with(regexp_matches(/could not be started: vault 'mkit': the token cannot read secret\/db \(403\)/))

      assert_raises(MKIt::Vault::Error) { run_all(flow) }
      pod.expects(:update).with(creation_error: cause.message)
      flow.failed(context, cause)
    end

    it 'does not fail when the pod is gone' do
      Pod.stubs(:find_by_name).with('p1').returns(nil)
      flow.failed(context, StandardError.new('x'))
    end

    describe 'run again, or racing with another creation' do
      let(:spec) { MKIt::Container::Spec.new(name: 'p1', service: stub(image: 'nginx', pods_network: 'mkit')) }

      it 'starts the container that already exists instead of creating another' do
        pod = stub(container_spec: spec, want: true, creation_error: nil)
        Pod.stubs(:find_by_name).with('p1').returns(pod)
        containers.stubs(:find).with('p1').returns(MKIt::Container::Info.new(id: 'abc', name: 'p1', running: false))
        containers.expects(:run).never
        containers.expects(:start).with('p1')
        pod.expects(:want).with('running')
        run_all(flow)
      end

      it 'leaves a pod that no longer exists alone' do
        Pod.stubs(:find_by_name).with('p1').returns(nil)
        containers.expects(:run).never
        containers.expects(:start).never
        run_all(flow)
      end
    end
  end

  describe MKIt::Workflow::DestroyPodWorkflow do
    let(:flow) { described_class.new(containers: containers) }
    let(:order) { sequence('destroy') }

    it 'is named destroy_pod' do
      assert_equal 'destroy_pod', flow.name
    end

    it 'stops the container with the time its service allows to exit, then removes it' do
      context['termination_grace_seconds'] = 12
      containers.expects(:stop).with('p1', timeout: 12).in_sequence(order)
      containers.expects(:remove).with('p1').in_sequence(order)
      run_all(flow)
    end

    it 'stops with the time of the runtime when the context has none' do
      containers.expects(:stop).with('p1').in_sequence(order)
      containers.expects(:remove).with('p1').in_sequence(order)
      run_all(flow)
    end

    it 'swallows runtime errors so the pod can be destroyed anyway' do
      containers.stubs(:stop).raises(MKIt::Container::Error, 'gone')
      containers.stubs(:remove).raises(MKIt::Container::Error, 'gone')
      run_all(flow)
    end

    it 'removes the container even when it could not be stopped' do
      containers.stubs(:stop).raises(MKIt::Container::Error, 'busy')
      containers.expects(:remove).with('p1')
      run_all(flow)
    end
  end

  describe MKIt::Workflow::ReplacePodWorkflow do
    let(:flow) { described_class.new(containers: containers, networks: networks) }
    let(:context) { { 'pod_name' => 'new', 'old_pod_id' => 7, 'service_id' => 3 } }
    let(:new_pod) { stub(id: 9, ready?: false) }

    let(:service) { stub(wanted_running?: true) }

    before do
      MkitJob.stubs(:publish)
      Pod.stubs(:find_by_name).with('new').returns(new_pod)
      Service.stubs(:find_by).with(id: 3).returns(service)
    end

    def step(name)
      flow.steps.find { |s| s.name == name }
    end

    it 'fails the step when the new pod no longer exists, so the old one keeps serving' do
      Pod.stubs(:find_by_name).with('new').returns(nil)
      containers.expects(:run).never
      assert_raises(MKIt::Container::Error) { flow.run_step(step(:run_container), context) }
    end

    it 'is named replace_pod' do
      assert_equal 'replace_pod', flow.name
    end

    it 'waits for the new pod to be ready' do
      result = flow.run_step(step(:wait_ready), context)
      assert_instance_of MKIt::Workflow::Wait, result
      assert_equal 'pod_ready', result.event.to_s
      assert_equal 9, result.key
    end

    it 'waits as long as mkit.workflow.ready_timeout says' do
      flow = described_class.new(containers: containers, networks: networks, settings: MKIt::Workflow.settings({ 'ready_timeout' => 45 }))
      assert_equal 45, flow.run_step(flow.steps.find { |s| s.name == :wait_ready }, context).timeout
    end

    it 'waits 300 seconds when nothing is configured' do
      assert_equal 300, flow.run_step(step(:wait_ready), context).timeout
    end

    it 'does not wait when the new pod is already ready' do
      Pod.stubs(:find_by_name).with('new').returns(stub(id: 9, ready?: true))
      assert_nil flow.run_step(step(:wait_ready), context)
    end

    describe 'a service that is not wanted running (stopped, or gone)' do
      let(:old) { stub(drain_seconds: 5) }

      before do
        Pod.stubs(:find_by).with(id: 7).returns(old)
        service.stubs(:wanted_running?).returns(false)
      end

      it 'does not create the container of the new pod, and discards the pod' do
        containers.expects(:run).never
        new_pod.expects(:destroy)
        assert_raises(MKIt::Workflow::Cancel) { flow.run_step(step(:run_container), context) }
      end

      it 'does not take the old pod out of the proxy' do
        old.expects(:drain).never
        assert_raises(MKIt::Workflow::Cancel) { flow.run_step(step(:drain_old), context) }
      end

      it 'does not retire the old pod' do
        old.expects(:destroy).never
        assert_raises(MKIt::Workflow::Cancel) { flow.run_step(step(:retire_old), context) }
      end

      it 'gives up the same way when the service is gone' do
        Service.stubs(:find_by).with(id: 3).returns(nil)
        assert_raises(MKIt::Workflow::Cancel) { flow.run_step(step(:drain_old), context) }
      end
    end

    it 'is: start the new pod, wait for it, drain the old one, wait, retire it, go on' do
      assert_equal %i[run_container wait_ready drain_old wait_drain retire_old next_replacement], flow.steps.map(&:name)
    end

    describe 'draining the old pod' do
      let(:old) { mock('old') }

      before { Pod.stubs(:find_by).with(id: 7).returns(old) }

      it 'takes it out of the proxy while it runs on' do
        old.stubs(:drain_seconds).returns(5)
        old.expects(:drain)
        flow.run_step(step(:drain_old), context)
      end

      it 'does not touch it when the service does not drain' do
        old.stubs(:drain_seconds).returns(0)
        old.expects(:drain).never
        flow.run_step(step(:drain_old), context)
      end

      it 'is not an error when the old pod is already gone' do
        Pod.stubs(:find_by).with(id: 7).returns(nil)
        assert_nil flow.run_step(step(:drain_old), context)
        assert_nil flow.run_step(step(:wait_drain), context)
      end

      it 'pauses for the drain seconds of its service' do
        old.stubs(:drain_seconds).returns(8)
        result = flow.run_step(step(:wait_drain), context)

        assert_predicate result, :pause?
        assert_equal 8, result.timeout
      end

      it 'does not pause without a drain' do
        old.stubs(:drain_seconds).returns(0)
        assert_nil flow.run_step(step(:wait_drain), context)
      end

      it 'takes the old pod back into the proxy when the workflow is undone' do
        old.expects(:undrain)
        flow.undo_step(step(:drain_old), context)
      end
    end

    it 'destroys the old pod' do
      old = mock('old')
      old.expects(:destroy)
      Pod.stubs(:find_by).with(id: 7).returns(old)
      flow.run_step(step(:retire_old), context)
    end

    it 'asks for the next replacement' do
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 3)
      flow.run_step(step(:next_replacement), context)
    end

    it 'discards the new pod when it has to be undone' do
      new_pod.expects(:destroy)
      flow.undo_step(step(:run_container), context)
    end
  end

  describe MKIt::Workflow::RetirePodWorkflow do
    let(:flow) { described_class.new }
    let(:context) { { 'old_pod_id' => 7, 'service_id' => 3 } }
    let(:old) { mock('old') }
    let(:service) { stub(wanted_running?: true) }

    before do
      MkitJob.stubs(:publish)
      Pod.stubs(:find_by).with(id: 7).returns(old)
      Service.stubs(:find_by).with(id: 3).returns(service)
    end

    def step(name)
      flow.steps.find { |s| s.name == name }
    end

    it 'is named retire_pod' do
      assert_equal 'retire_pod', flow.name
    end

    it 'is: drain the pod, wait, retire it, ask for the next one' do
      assert_equal %i[drain_old wait_drain retire_old next_retirement], flow.steps.map(&:name)
    end

    it 'takes the pod out of the proxy while it runs on, waits the drain seconds and destroys it' do
      old.stubs(:drain_seconds).returns(8)
      old.expects(:drain)
      old.expects(:destroy)
      flow.run_step(step(:drain_old), context)
      assert_equal 8, flow.run_step(step(:wait_drain), context).timeout
      flow.run_step(step(:retire_old), context)
    end

    it 'does not drain nor wait when the service does not drain' do
      old.stubs(:drain_seconds).returns(0)
      old.expects(:drain).never
      flow.run_step(step(:drain_old), context)
      assert_nil flow.run_step(step(:wait_drain), context)
    end

    it 'gives up when the service is not wanted running' do
      service.stubs(:wanted_running?).returns(false)
      old.expects(:destroy).never
      assert_raises(MKIt::Workflow::Cancel) { flow.run_step(step(:drain_old), context) }
      assert_raises(MKIt::Workflow::Cancel) { flow.run_step(step(:retire_old), context) }
    end

    it 'takes the pod back into the proxy when it is undone' do
      old.expects(:undrain)
      flow.undo_step(step(:drain_old), context)
    end

    it 'asks for the next one' do
      MkitJob.expects(:publish).with(topic: :rollout_next, service_id: 3)
      flow.run_step(step(:next_retirement), context)
    end
  end
end
