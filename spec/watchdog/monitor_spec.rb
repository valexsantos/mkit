# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/watchdog/result'
require 'mkit/watchdog/tracker'
require 'mkit/watchdog/monitor'

class MkitJob; end unless defined?(MkitJob)

describe MKIt::Watchdog::Monitor do
  let(:t0) { Time.utc(2026, 11, 25, 10, 0, 0) }
  let(:containers) { mock('containers') }
  let(:http) { mock('http check') }
  let(:cmd) { mock('cmd check') }
  let(:tcp) { mock('tcp check') }
  let(:pods) { [] }
  let(:monitor) do
    described_class.new(containers: containers, checks: { 'http' => http, 'tcp' => tcp, 'cmd' => cmd }, pods: -> { pods })
  end
  let(:ok) { MKIt::Watchdog::Result.pass }
  let(:down) { MKIt::Watchdog::Result.fail('http /health answered 503') }
  let(:info) { MKIt::Container::Info.new(id: 'abc', name: 'web', running: true) }

  def probe(kind, type: 'http', **attrs)
    stub({ kind: kind, probe_type: type, interval: 10, timeout: 1, failure_threshold: 2,
                     success_threshold: 1, initial_delay: 0 }.merge(attrs))
  end

  def pod(probes, started_at: t0, id: 1, startup_ok: true)
    service = stub(probes: probes)
    stub("pod #{id}", id: id, name: 'web', service_id: 9, ip: '10.0.0.5', started_at: started_at, service: service, startup_ok: startup_ok,
                      apply_probe: true, sync: true, note_exit: true)
  end

  before do
    MkitJob.stubs(:publish)
    containers.stubs(:find).with('web').returns(info)
  end

  it 'runs the probe of its type and leaves pods without probes alone' do
    pods << pod([probe('readiness')]) << pod([], id: 2)
    http.expects(:call).once.returns(ok)
    monitor.tick(t0)
  end

  it 'does not run a probe before it is due' do
    pods << pod([probe('readiness', initial_delay: 5)])
    http.expects(:call).never
    monitor.tick(t0 + 4)
  end

  it 'runs it again every interval, not before' do
    pods << pod([probe('readiness')])
    http.expects(:call).twice.returns(ok)
    monitor.tick(t0)
    monitor.tick(t0 + 9)
    monitor.tick(t0 + 10)
  end

  describe 'readiness' do
    it 'makes the pod ready when the probe passes and refreshes the proxy' do
      p1 = pod([probe('readiness')])
      pods << p1
      http.stubs(:call).returns(ok)
      p1.expects(:apply_probe).with(:readiness, true, nil)
      p1.expects(:sync).with(info)
      monitor.tick(t0)
    end

    it 'takes the pod out after failure_threshold failures, with the reason' do
      p1 = pod([probe('readiness')])
      pods << p1
      http.stubs(:call).returns(down)
      p1.expects(:apply_probe).with(:readiness, false, 'http /health answered 503')
      monitor.tick(t0)
      monitor.tick(t0 + 10)
    end

    it 'does not touch the pod while the state does not change' do
      p1 = pod([probe('readiness')])
      pods << p1
      http.stubs(:call).returns(ok)
      p1.expects(:apply_probe).once
      3.times { |i| monitor.tick(t0 + (10 * i)) }
    end
  end

  describe 'when the runtime does not answer' do
    let(:answers) { [false] }
    let(:monitor) do
      described_class.new(containers: containers, checks: { 'http' => http, 'tcp' => tcp, 'cmd' => cmd }, pods: -> { pods },
                          runtime_answers: -> { answers.first })
    end

    it 'does not count a failed probe against the pod (it may fail because the runtime is away), and runs it again' do
      p1 = pod([probe('liveness', failure_threshold: 1)])
      pods << p1
      http.stubs(:call).returns(down)
      MkitJob.expects(:publish).never
      p1.expects(:apply_probe).never
      monitor.tick(t0)
      monitor.tick(t0 + 1)
    end

    it 'counts it again when the runtime answers' do
      p1 = pod([probe('liveness', failure_threshold: 1)])
      pods << p1
      http.stubs(:call).returns(down)
      answers[0] = true
      MkitJob.expects(:publish).with(topic: :halt_pod, service_id: 9, pod_id: 1)
      monitor.tick(t0)
    end

    it 'stops the tick with one warning when a command probe finds the runtime away' do
      p1 = pod([probe('liveness', type: 'cmd', failure_threshold: 1)])
      pods << p1
      cmd.stubs(:call).raises(MKIt::Container::RuntimeDown, 'cannot reach socket')
      MkitJob.expects(:publish).never
      MKItLogger.expects(:warn).once.with(regexp_matches(/runtime is away/))
      monitor.tick(t0)
    end
  end

  describe 'liveness' do
    it 'halts the pod after failure_threshold failures' do
      p1 = pod([probe('liveness')])
      pods << p1
      http.stubs(:call).returns(down)
      p1.expects(:apply_probe).with(:liveness, false, 'http /health answered 503')
      p1.expects(:note_exit).with('liveness') # the restart counts the reason the probe gave
      MkitJob.expects(:publish).with(topic: :halt_pod, service_id: 9, pod_id: 1)
      monitor.tick(t0)
      monitor.tick(t0 + 10)
    end

    it 'does not halt on a passing probe' do
      pods << pod([probe('liveness')])
      http.stubs(:call).returns(ok)
      MkitJob.expects(:publish).never
      monitor.tick(t0)
    end
  end

  describe 'startup' do
    it 'runs alone until it passes, with the liveness and readiness suspended' do
      p1 = pod([probe('startup'), probe('liveness'), probe('readiness')], startup_ok: false)
      pods << p1
      http.expects(:call).once.returns(ok)
      p1.expects(:apply_probe).with(:startup, true, nil)
      monitor.tick(t0)
    end

    it 'is left alone once it passed' do
      p1 = pod([probe('startup'), probe('liveness')])
      pods << p1
      http.expects(:call).once.returns(ok) # the liveness only
      p1.expects(:apply_probe).with(:liveness, true, nil)
      monitor.tick(t0)
    end

    it 'halts the pod after failure_threshold failures' do
      p1 = pod([probe('startup')], startup_ok: false)
      pods << p1
      http.stubs(:call).returns(down)
      p1.expects(:apply_probe).with(:startup, false, 'http /health answered 503')
      MkitJob.expects(:publish).with(topic: :halt_pod, service_id: 9, pod_id: 1)
      monitor.tick(t0)
      monitor.tick(t0 + 10)
    end

    it 'does not halt a pod that is still starting while it fails less than the threshold' do
      pods << pod([probe('startup', failure_threshold: 3)], startup_ok: false)
      http.stubs(:call).returns(down)
      MkitJob.expects(:publish).never
      monitor.tick(t0)
    end
  end

  it 'starts over when the container of the pod was started again' do
    pods << pod([probe('readiness', success_threshold: 2)])
    http.stubs(:call).returns(ok)
    monitor.tick(t0)
    pods.clear
    restarted = pod([probe('readiness', success_threshold: 2)], started_at: t0 + 5)
    pods << restarted
    restarted.expects(:apply_probe).never # one success is not enough in the new run
    monitor.tick(t0 + 5)
  end

  it 'runs the tcp probes with the tcp check' do
    pods << pod([probe('readiness', type: 'tcp')])
    tcp.expects(:call).returns(ok)
    monitor.tick(t0)
  end

  it 'runs the cmd probes with the cmd check' do
    pods << pod([probe('readiness', type: 'cmd')])
    cmd.expects(:call).returns(ok)
    monitor.tick(t0)
  end

  it 'counts an unexpected error of a check as a failed probe and keeps going' do
    p1 = pod([probe('readiness', failure_threshold: 1)])
    pods << p1
    http.stubs(:call).raises(RuntimeError, 'boom')
    p1.expects(:apply_probe).with(:readiness, false, includes('boom'))
    monitor.tick(t0)
  end

  describe 'while the daemon is not ready' do
    it 'does not probe: what it knows of the pods may not be the ones that run' do
      pod = stub('pod', id: 1)
      pod.expects(:service).never
      described_class.new(containers: containers, checks: {}, pods: -> { [pod] }, ready: -> { false }).tick
    end
  end
end
