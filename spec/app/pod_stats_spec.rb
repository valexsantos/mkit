# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/errors'
require 'mkit/container/models'
require 'mkit/app/helpers/pod_stats'

# The CPU and memory of the pods that are running, for GET /metrics: read together, kept for a few seconds, and what
# could not be read is left out (never said as zero).
describe MKIt::PodStats do
  # answers by container id: a Stats, nil, an Exception to raise, a number of seconds to hang, or [seconds, Stats]
  class FakeStatsContainers
    attr_reader :calls

    def initialize(answers)
      @answers = answers
      @calls = Hash.new(0)
      @lock = Mutex.new
    end

    def stats(id)
      @lock.synchronize { @calls[id] += 1 }
      answer = @answers.fetch(id)
      return sleep(answer) if answer.is_a?(Numeric)
      raise answer if answer.is_a?(Exception)
      return answer.last.tap { sleep(answer.first) } if answer.is_a?(Array) # [seconds it takes, the reading]

      answer
    end
  end

  let(:now) { [100.0] }
  let(:clock) { -> { now.first } }
  let(:used) { MKIt::Container::Stats.new(cpu_seconds: 12.5, memory_bytes: 4096) }

  def pod(container, name: "web-#{container}", service: 'web', limit: nil)
    { service: service, pod: name, container: container, memory_limit_bytes: limit }
  end

  def reader(answers, options = {})
    @containers = FakeStatsContainers.new(answers)
    described_class.new(containers: @containers, ttl: 10, timeout: 2, clock: clock, **options)
  end

  it 'says what each pod uses, with the limit of its service' do
    result = reader('a' => used).read([pod('a', limit: 134_217_728)])

    assert_equal [{ service: 'web', pod: 'web-a', cpu_seconds: 12.5, memory_bytes: 4096, memory_limit_bytes: 134_217_728 }], result
  end

  it 'keeps the limit nil when the service has none' do
    assert_nil reader('a' => used).read([pod('a')]).first[:memory_limit_bytes]
  end

  it 'leaves out a pod whose container is gone (nil) or fails, and says the others' do
    result = reader('a' => used, 'b' => nil, 'c' => MKIt::Container::Error.new('boom')).read([pod('a'), pod('b'), pod('c')])

    assert_equal %w[web-a], result.map { |r| r[:pod] }
  end

  it 'does not ask for a pod that has no container' do
    result = reader('a' => used).read([pod(nil, name: 'new'), pod('', name: 'empty'), pod('a')])

    assert_equal %w[web-a], result.map { |r| r[:pod] }
  end

  it 'leaves out a reading that says nothing' do
    assert_empty reader('a' => MKIt::Container::Stats.new).read([pod('a')])
  end

  it 'reads the pods together: the time is the slowest one, not the sum' do
    answers = (1..6).to_h { |i| ["c#{i}", 0.3] }.merge('c1' => used)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    reader(answers).read((1..6).map { |i| pod("c#{i}") })

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.0
  end

  it 'does not wait for a container that hangs longer than the timeout, and says the others' do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = described_class.new(containers: FakeStatsContainers.new('a' => used, 'slow' => 30), ttl: 10, timeout: 0.3)
                            .read([pod('a'), pod('slow')])

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.0
    assert_equal %w[web-a], result.map { |r| r[:pod] }
  end

  it 'does not drop the same pods on every scrape when it runs out of time: the next read goes on where this one stopped' do
    pods = (1..10).map { |i| pod("c#{i}") }
    subject = described_class.new(containers: FakeStatsContainers.new((1..10).to_h { |i| ["c#{i}", [0.3, used]] }), ttl: 0,
                                  timeout: 0.7, threads: 2)
    seen = []
    first = subject.read(pods).map { |r| r[:pod] }
    seen |= first
    3.times { seen |= subject.read(pods).map { |r| r[:pod] } }

    assert_operator first.size, :<, 10 # it did run out of time
    assert_equal pods.map { |p| p[:pod] }.sort, seen.sort
  end

  it 'asks the runtime once for the same container within the ttl' do
    subject = reader('a' => used)
    subject.read([pod('a')])
    now[0] += 9
    subject.read([pod('a')])

    assert_equal 1, @containers.calls['a']
  end

  it 'asks again when the ttl has passed' do
    subject = reader('a' => used)
    subject.read([pod('a')])
    now[0] += 11
    subject.read([pod('a')])

    assert_equal 2, @containers.calls['a']
  end

  it 'does not keep a failure: the next reading tries again' do
    subject = reader('a' => MKIt::Container::Error.new('boom'))
    2.times { subject.read([pod('a')]) }

    assert_equal 2, @containers.calls['a']
  end
end
