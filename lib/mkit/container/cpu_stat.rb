# frozen_string_literal: true

module MKIt
  module Container
    # The CPU throttling of a container as its cgroup (v2) says it in `cpu.stat`: the periods of the CPU quota, how many
    # of them the container was held back in, and for how long. The runtimes' API has it in `throttling_data` but leaves
    # it at zero (Podman 4.9.3), so the cgroup is the source.
    module CpuStat
      MICROSECONDS = 1_000_000.0

      NONE = { periods: nil, throttled_periods: nil, throttled_seconds: nil }.freeze

      # the text of a cpu.stat; a value the file does not have is nil, and so is all of it for a cgroup with no CPU quota
      # (it has no periods: there is nothing to be held back from)
      def self.parse(text)
        values = text.to_s.each_line.to_h { |line| line.split }
        periods = integer(values['nr_periods'])
        return NONE.dup if periods.nil? || periods.zero?

        { periods: periods, throttled_periods: integer(values['nr_throttled']),
          throttled_seconds: values['throttled_usec'] && Integer(values['throttled_usec']) / MICROSECONDS }
      end

      # the cpu.stat at `path`, nil when it cannot be read (no such cgroup, no permission)
      def self.read(path)
        parse(File.read(path))
      rescue SystemCallError
        nil
      end

      def self.integer(value)
        value && Integer(value)
      end
      private_class_method :integer
    end
  end
end
