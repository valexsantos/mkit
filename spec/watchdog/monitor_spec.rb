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
  let(:pods) { [] }
  let(:known_ids) { [1, 2] } # the pods that still exist, live or not
  let(:monitor) do
    described_class.new(containers: containers, checks: { 'http' => http, 'cmd' => cmd }, pods: -> { pods },
                        known_ids: -> { known_ids })
  end
  let(:ok) { MKIt::Watchdog::Result.pass }
  let(:down) { MKIt::Watchdog::Result.fail('http /health answered 503') }
  let(:info) { MKIt::Container::Info.new(id: 'abc', name: 'web', running: true) }

  def probe(kind, type: 'http', **attrs)
    stub({ kind: kind, probe_type: type, interval: 10, timeout: 1, failure_threshold: 2,
                     success_threshold: 1, initial_delay: 0 }.merge(attrs))
  end

  def pod(probes, started_at: t0, id: 1)
    service = stub(probes: probes)
    stub("pod #{id}", id: id, name: 'web', service_id: 9, ip: '10.0.0.5', started_at: started_at, service: service,
                      apply_probe: true, sync: true)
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

  describe 'liveness' do
    it 'restarts the pod after failure_threshold failures' do
      p1 = pod([probe('liveness')])
      pods << p1
      http.stubs(:call).returns(down)
      p1.expects(:apply_probe).with(:liveness, false, 'http /health answered 503')
      MkitJob.expects(:publish).with(topic: :restart_pod, service_id: 9, pod_id: 1)
      monitor.tick(t0)
      monitor.tick(t0 + 10)
    end

    it 'does not restart on a passing probe' do
      pods << pod([probe('liveness')])
      http.stubs(:call).returns(ok)
      MkitJob.expects(:publish).never
      monitor.tick(t0)
    end

    it 'waits longer before probing a pod that was restarted before (backoff)' do
      failing = pod([probe('liveness', failure_threshold: 1)])
      pods << failing
      http.stubs(:call).returns(down)
      monitor.tick(t0)
      # the container restarted: a new run of the same pod
      pods.clear
      pods << pod([probe('liveness', failure_threshold: 1)], started_at: t0 + 20)
      http.expects(:call).never
      monitor.tick(t0 + 24)
      http.expects(:call).once.returns(ok)
      monitor.tick(t0 + 25)
    end

    it 'takes the backoff from the settings (mkit.watchdog)' do
      settings = MKIt::Watchdog.settings({ 'backoff_base' => 1, 'backoff_max' => 2 })
      monitor = described_class.new(containers: containers, checks: { 'http' => http, 'cmd' => cmd },
                                    pods: -> { pods }, known_ids: -> { known_ids }, settings: settings)
      pods << pod([probe('liveness', failure_threshold: 1)])
      http.stubs(:call).returns(down)
      monitor.tick(t0)
      pods.clear
      pods << pod([probe('liveness', failure_threshold: 1)], started_at: t0 + 20)
      http.expects(:call).never
      monitor.tick(t0 + 20)
      http.expects(:call).once.returns(ok)
      monitor.tick(t0 + 21)
    end

    it 'forgets the backoff of a pod that was destroyed' do
      pods << pod([probe('liveness', failure_threshold: 1)])
      http.stubs(:call).returns(down)
      monitor.tick(t0)
      pods.clear
      known_ids.clear # the pod is gone, not just stopped
      monitor.tick(t0 + 1)
      known_ids << 1
      pods << pod([probe('liveness', failure_threshold: 1)], started_at: t0 + 20)
      http.expects(:call).once.returns(ok) # no backoff: it is probed as soon as it is due
      monitor.tick(t0 + 20)
    end

    it 'forgets the backoff once the pod is healthy again' do
      pods << pod([probe('liveness', failure_threshold: 1)])
      http.stubs(:call).returns(down)
      monitor.tick(t0)
      pods.clear
      pods << pod([probe('liveness', failure_threshold: 1)], started_at: t0 + 20)
      http.stubs(:call).returns(ok)
      monitor.tick(t0 + 25)
      pods.clear
      pods << pod([probe('liveness', failure_threshold: 1)], started_at: t0 + 60)
      http.expects(:call).once.returns(ok)
      monitor.tick(t0 + 60)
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
end
