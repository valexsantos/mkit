# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require 'mkit/host'

# the samples are /proc/loadavg and /proc/meminfo of a Linux machine
describe MKIt::Host do
  PROC = File.expand_path('../fixtures/proc', __FILE__)

  def sample(name)
    File.read(File.join(PROC, name))
  end

  describe '.parse_loadavg' do
    it 'reads the load of the last 1, 5 and 15 minutes' do
      load = described_class.parse_loadavg(sample('loadavg'))

      assert_equal 3, load.size
      assert(load.all? { |n| n.is_a?(Float) && n >= 0 })
    end

    it 'is nil for a text that is not a load average' do
      assert_nil described_class.parse_loadavg('')
      assert_nil described_class.parse_loadavg('not a load')
    end
  end

  describe '.parse_meminfo' do
    let(:memory) { described_class.parse_meminfo(sample('meminfo')) }

    it 'converts kB to bytes' do
      total_kb = sample('meminfo')[/^MemTotal:\s+(\d+) kB/, 1].to_i

      assert_equal total_kb * 1024, memory['total']
    end

    it 'has the memory that is available and the memory that is used' do
      assert_operator memory['available'], :>, 0
      assert_equal memory['total'] - memory['available'], memory['used']
    end

    it 'is nil when the text has no MemTotal or MemAvailable' do
      assert_nil described_class.parse_meminfo("Buffers: 1 kB\n")
    end
  end

  describe '#snapshot' do
    it 'puts together the cpus, the load and the memory' do
      snap = described_class.new(proc_dir: PROC, cpus: 4).snapshot

      assert_equal 4, snap['cpus']
      assert_equal 3, snap['load'].size
      assert_operator snap['memory']['total'], :>, 0
    end

    it 'has no load and no memory when /proc is not there (not Linux, not readable), and does not fail' do
      Dir.mktmpdir do |empty|
        snap = described_class.new(proc_dir: empty, cpus: 2).snapshot

        assert_equal({ 'cpus' => 2, 'load' => nil, 'memory' => nil }, snap)
      end
    end
  end
end
