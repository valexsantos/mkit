# frozen_string_literal: true

require 'etc'

module MKIt
  # What the machine the daemon runs on says about its cpu and memory (Linux, read from /proc). Anything that cannot be
  # read is nil: the daemon keeps working on a machine without /proc.
  class Host
    KB = 1024

    def initialize(proc_dir: '/proc', cpus: Etc.nprocessors)
      @proc_dir = proc_dir
      @cpus = cpus
    end

    # { 'cpus' => Integer, 'load' => [1, 5, 15 minutes] | nil, 'memory' => { 'total', 'available', 'used' } | nil }
    def snapshot
      {
        'cpus' => @cpus,
        'load' => self.class.parse_loadavg(read('loadavg')),
        'memory' => self.class.parse_meminfo(read('meminfo'))
      }
    end

    # "0.12 0.34 0.56 1/234 5678" => [0.12, 0.34, 0.56]
    def self.parse_loadavg(text)
      numbers = text.to_s.split.first(3)
      return nil unless numbers.size == 3 && numbers.all? { |n| n.match?(/\A\d+(\.\d+)?\z/) }

      numbers.map(&:to_f)
    end

    # the lines of /proc/meminfo, in kB => bytes; nil without MemTotal and MemAvailable
    def self.parse_meminfo(text)
      total = kilobytes(text, 'MemTotal')
      available = kilobytes(text, 'MemAvailable')
      return nil unless total && available

      { 'total' => total * KB, 'available' => available * KB, 'used' => (total - available) * KB }
    end

    def self.kilobytes(text, key)
      text.to_s[/^#{key}:\s+(\d+) kB/, 1]&.to_i
    end
    private_class_method :kilobytes

    private

    def read(name)
      File.read(File.join(@proc_dir, name))
    rescue SystemCallError
      nil
    end
  end
end
