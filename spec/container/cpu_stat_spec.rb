# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'mkit/container/models'
require 'mkit/container/cpu_stat'

# the cpu.stat of a cgroup v2 as a Podman container with --cpus 0.3 and a busy loop showed it
describe MKIt::Container::CpuStat do
  let(:text) do
    <<~STAT
      usage_usec 2464858
      user_usec 2454209
      system_usec 10649
      core_sched.force_idle_usec 0
      nr_periods 82
      nr_throttled 81
      throttled_usec 1535527
      nr_bursts 0
      burst_usec 0
    STAT
  end

  it 'says the periods, the throttled ones and the time throttled in seconds' do
    assert_equal({ periods: 82, throttled_periods: 81, throttled_seconds: 1.535527 }, MKIt::Container::CpuStat.parse(text))
  end

  it 'says nothing for what the file does not have (a cgroup without a cpu quota)' do
    only_usage = "usage_usec 10\nuser_usec 10\nsystem_usec 0\n"

    assert_equal({ periods: nil, throttled_periods: nil, throttled_seconds: nil }, MKIt::Container::CpuStat.parse(only_usage))
  end

  it 'says nothing for a cgroup with no CPU quota: its periods are zero, there is nothing to be held back from' do
    no_quota = "usage_usec 10\nnr_periods 0\nnr_throttled 0\nthrottled_usec 0\n"

    assert_equal({ periods: nil, throttled_periods: nil, throttled_seconds: nil }, MKIt::Container::CpuStat.parse(no_quota))
  end

  it 'reads the file of a cgroup' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'cpu.stat'), text)

      assert_equal 82, MKIt::Container::CpuStat.read(File.join(dir, 'cpu.stat'))[:periods]
    end
  end

  it 'is nil when the file cannot be read' do
    assert_nil MKIt::Container::CpuStat.read('/nonexistent/cgroup/cpu.stat')
  end
end

describe 'MKIt::Container::Stats' do
  it 'has no throttling until a source says it' do
    stats = MKIt::Container::Stats.new(cpu_seconds: 1.0, memory_bytes: 2)

    assert_equal [nil, nil, nil], [stats.periods, stats.throttled_periods, stats.throttled_seconds]
  end
end
