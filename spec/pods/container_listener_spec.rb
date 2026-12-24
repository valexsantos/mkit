# frozen_string_literal: true

require 'spec_helper'
require 'mkit/pods/container_listener'
require 'mkit/runtime_health'

# The pod model needs the whole application: a stand-in with the same finder is enough here.
class Pod; end unless defined?(Pod)

describe MKIt::ContainerListener do
  let(:containers) { mock('containers') }
  let(:events) { mock('events') }
  let(:api) { stub(containers: containers, events: events) }
  let(:service) { mock('service') }
  let(:pod) { stub('pod', service: service, name: 'web', note_exit: true) }
  let(:reconciler) { stub('reconciler', call: []) }
  let(:kernel_oom) { stub('kernel_oom', killed?: false) }
  let(:listener) { described_class.new(api: api, reconciler: reconciler, runtime: stub('runtime'), kernel_oom: kernel_oom) }

  def event(kind, action, id: 'abc', name: 'web')
    MKIt::Container::Event.new(kind: kind, action: action, container_id: id, container_name: name)
  end

  def handle(event)
    listener.send(:parse_message, event)
  end

  describe 'container events' do
    before { Pod.stubs(:find_by).with(name: 'web').returns(pod) }

    it 'records the container id and status on create' do
      pod.expects(:pod_id=).with('abc')
      pod.expects(:status=).with(MKIt::Status::CREATED)
      pod.expects(:save)
      service.expects(:update_status!)
      handle(event(:container, :create))
    end

    it 'records the container id, counts the start and syncs ip and state on start' do
      info = MKIt::Container::Info.new(id: 'abc', name: 'web', running: true, addresses: { 'mkit' => '10.0.0.5' })
      containers.expects(:find).with('abc').returns(info)
      pod.expects(:pod_id=).with('abc')
      pod.expects(:mark_started)
      pod.expects(:sync).with(info)
      pod.expects(:save)
      service.expects(:update_status!)
      handle(event(:container, :start))
    end

    %i[kill stop].each do |action|
      it "recomputes the service status on #{action}" do
        service.expects(:update_status!)
        handle(event(:container, action))
      end
    end

    describe 'die' do
      def die(code: 1)
        MKIt::Container::Event.new(kind: :container, action: :die, container_id: 'abc', container_name: 'web', exit_code: code)
      end

      def info(**attrs)
        MKIt::Container::Info.new(id: 'abc', name: 'web', **attrs)
      end

      before do
        service.stubs(:update_status!)
        pod.stubs(:mark_exited)
        pod.stubs(:sync)
      end

      it 'keeps the exit code and takes the pod out of the ready ones' do
        info = info(running: false, exit_code: 137)
        containers.stubs(:find).returns(info)
        containers.stubs(:logs).returns('')
        pod.expects(:mark_exited).with(137)
        pod.expects(:sync).with(info)
        handle(die(code: 137))
      end

      it 'notes why it ended: a code that is not 0 is a crash, 0 an exit, and the runtime saying oom wins' do
        containers.stubs(:logs).returns('')
        MKItLogger.stubs(:error)
        MKItLogger.stubs(:info)
        [[info(exit_code: 1), 1, 'crash', false], [info(exit_code: 0), 0, 'exit', false],
         [info(exit_code: 137, oom_killed: true), 137, 'oom', true]].each do |found, code, reason, forced|
          containers.stubs(:find).returns(found)
          pod.expects(:note_exit).with(reason, force: forced)
          handle(die(code: code))
        end
      end

      it 'asks the kernel log when it was killed (137) and the runtime did not say oom: Podman does not' do
        containers.stubs(:logs).returns('')
        containers.stubs(:find).returns(info(exit_code: 137, oom_killed: false))
        kernel_oom.expects(:killed?).with('abc').returns(true)
        MKItLogger.stubs(:error)
        pod.expects(:note_exit).with('oom', force: true)
        handle(die(code: 137))
      end

      it 'leaves it a crash when the kernel log does not say it, and does not ask for another code' do
        containers.stubs(:logs).returns('')
        containers.stubs(:find).returns(info(exit_code: 137))
        MKItLogger.stubs(:warn)
        MKItLogger.stubs(:error)
        kernel_oom.expects(:killed?).once.returns(false)
        pod.expects(:note_exit).with('crash', force: false)
        handle(die(code: 137))
        pod.expects(:note_exit).with('crash', force: false)
        handle(die(code: 1))
      end

      it 'recomputes the service status' do
        containers.stubs(:find).returns(nil)
        containers.stubs(:logs).returns('')
        service.expects(:update_status!)
        handle(die)
      end

      it 'logs the exit code with the last output of the container' do
        containers.stubs(:find).returns(info(exit_code: 1))
        containers.expects(:logs).with('web', tail: 20).returns("starting\nFATAL: bad config\n")
        MKItLogger.expects(:error).with(all_of(includes('pod web died with exit code 1'),
                                               includes('last output:'), includes('FATAL: bad config')))
        handle(die)
      end

      it 'logs the runtime error and the oom kill' do
        containers.stubs(:find).returns(info(exit_code: 137, oom_killed: true, error: 'cannot start'))
        containers.stubs(:logs).returns('')
        MKItLogger.expects(:error).with(all_of(includes('exit code 137'), includes('out of memory'),
                                               includes('runtime error: cannot start')))
        pod.expects(:note_exit).with('oom', force: true)
        handle(die(code: 137))
      end

      it 'is a warning when ended by a signal (stop, kill)' do
        containers.stubs(:find).returns(info(exit_code: 143))
        containers.stubs(:logs).returns('')
        MKItLogger.expects(:warn).with(includes('exit code 143'))
        MKItLogger.expects(:error).never
        handle(die(code: 143))
      end

      it 'only informs on a clean exit' do
        containers.stubs(:find).returns(info(exit_code: 0))
        MKItLogger.expects(:error).never
        containers.expects(:logs).never
        handle(die(code: 0))
      end

      it 'uses the inspected exit code when the event has none' do
        containers.stubs(:find).returns(info(exit_code: 2))
        containers.stubs(:logs).returns('')
        MKItLogger.expects(:error).with(includes('exit code 2'))
        handle(die(code: nil))
      end

      it 'still reports when the container is gone or its output cannot be read' do
        containers.stubs(:find).returns(nil)
        containers.stubs(:logs).raises(MKIt::Container::Error, 'gone')
        MKItLogger.expects(:error).with(includes('pod web died with exit code 1'))
        handle(die)
      end
    end

    it 'logs an out of memory event' do
      MKItLogger.expects(:error).with(includes('pod web ran out of memory'))
      pod.expects(:note_exit).with('oom', force: true)
      handle(event(:container, :oom))
    end

    it 'removes the pod from the proxy config when its container is destroyed' do
      pod.expects(:sync).with(nil)
      service.expects(:update_status!)
      handle(event(:container, :destroy))
    end

    it 'ignores other actions' do
      service.expects(:update_status!).never
      handle(event(:container, :rename))
    end

    it 'ignores containers that are not pods' do
      Pod.stubs(:find_by).with(name: 'other').returns(nil)
      service.expects(:update_status!).never
      handle(event(:container, :start, name: 'other'))
    end
  end

  describe 'network events' do
    let(:info) { MKIt::Container::Info.new(id: 'abc', name: 'web') }

    it 'syncs the pod ip and state when the container connects' do
      containers.expects(:find).with('abc').returns(info)
      Pod.stubs(:find_by).with(name: 'web').returns(pod)
      pod.expects(:sync).with(info)
      handle(event(:network, :connect, name: nil))
    end

    it 'does nothing on disconnect' do
      containers.stubs(:find).returns(info)
      Pod.stubs(:find_by).returns(pod)
      pod.expects(:sync).never
      handle(event(:network, :disconnect, name: nil))
    end

    it 'ignores network events without a container (create, destroy) without calling the runtime' do
      containers.expects(:find).never
      %i[create destroy].each { |action| handle(event(:network, action, id: nil, name: nil)) }
    end

    it 'ignores containers that no longer exist' do
      containers.expects(:find).with('abc').returns(nil)
      Pod.expects(:find_by).never
      handle(event(:network, :connect, name: nil))
    end

    it 'ignores containers that are not pods' do
      containers.stubs(:find).returns(info)
      Pod.stubs(:find_by).returns(nil)
      pod.expects(:sync).never
      handle(event(:network, :connect, name: nil))
    end
  end

  it 'ignores other kinds of event' do
    Pod.expects(:find_by).never
    handle(event(:image, :pull, id: nil, name: nil))
  end

  describe 'epochs of the runtime' do
    let(:alive) { [true] }
    let(:runtime) { MKIt::RuntimeHealth.new(probe: -> { raise MKIt::Container::Error, 'gone' unless alive.first }, down_after: 2) }
    let(:listener) { described_class.new(api: api, reconciler: reconciler, runtime: runtime, kernel_oom: stub('kernel_oom', killed?: false)) }

    before do
      reconciler.stubs(:failures).returns(0)
      listener.stubs(:sleep)
      runtime.check
    end

    def run_epoch(epoch = runtime.epoch)
      listener.send(:run_epoch, epoch)
      listener.instance_variable_get(:@stream)&.join
    end

    # a stream that stays open (the usual): the epoch goes on
    def run_epoch_with_open_stream
      events.stubs(:each).with { |**| sleep }
      listener.send(:run_epoch, runtime.epoch)
    ensure
      listener.instance_variable_get(:@stream)&.kill
    end

    it 'asks for the events since before it reconciles: what happens in between is replayed, not lost' do
      asked = nil
      reconciled_at = nil
      events.stubs(:each).with { |since:| asked = since }
      reconciler.stubs(:call).with { reconciled_at = Time.now }
      before = Time.now
      run_epoch

      assert_operator asked, :>=, before
      assert_operator asked, :<=, reconciled_at
    end

    it 'marks the pods as reconciled when the reconcile found nothing wrong' do
      run_epoch_with_open_stream

      assert runtime.reconciled?
    end

    it 'does not mark them while some pod could not be read, and goes on until none fails' do
      reconciler.stubs(:failures).returns(1).then.returns(1).then.returns(0)
      reconciler.expects(:call).times(3)
      run_epoch_with_open_stream

      assert runtime.reconciled?
    end

    it 'gives up when the epoch is over, and does not mark the pods of the next one' do
      events.stubs(:each)
      reconciler.stubs(:failures).returns(1)
      reconciler.stubs(:call).with { alive[0] = false; runtime.check; runtime.check; true }
      run_epoch

      refute runtime.reconciled?
    end

    it 'opens a new epoch when the stream drops and the runtime still answers (a quick restart)' do
      events.stubs(:each)
      run_epoch

      assert_equal 2, runtime.epoch
    end

    it 'waits for the runtime to come back when the stream drops because it went away' do
      events.stubs(:each).with { alive[0] = false; true }
      run_epoch
      runtime.check

      refute runtime.up?
      assert_equal 1, runtime.epoch
    end

    it 'keeps trying when the probe itself fails (not the runtime: no thread to make), and opens the epoch when it answers' do
      events.stubs(:each)
      runtime.stubs(:check).raises(ThreadError, "can't alloc thread").then.returns(true)
      run_epoch

      assert_equal 2, runtime.epoch
    end

    it 'a stream that is killed while it waits for the runtime ends (the daemon would never exit)' do
      waiting = Queue.new
      events.stubs(:each).with { waiting << :in_stream; sleep }
      thread = Thread.new { listener.send(:follow, runtime.epoch, Time.now) }
      waiting.pop
      runtime.stubs(:check).raises(ThreadError, "can't alloc thread")
      thread.kill

      assert thread.join(2), 'the thread kept running after the kill'
    end

    it 'a stream of an epoch that is over does not open another one' do
      events.stubs(:each)
      listener.send(:run_epoch, 1)
      listener.instance_variable_get(:@stream).join
      epoch = runtime.epoch
      listener.send(:lost, 1)

      assert_equal epoch, runtime.epoch
    end

    it 'enqueues the events of the stream' do
      e = event(:container, :start)
      events.stubs(:each).yields(e)
      run_epoch

      assert_same e, listener.instance_variable_get(:@queue).pop
    end

    it 'starts an epoch each time the runtime comes up, and one that is already up when it starts listening' do
      events.stubs(:each)
      listener.expects(:run_epoch).with(runtime.epoch)
      listener.start
      listener.instance_variable_get(:@epochs).each(&:join)
      listener.stop
    end
  end
end
