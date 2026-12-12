# frozen_string_literal: true

require 'mkit/container/errors'
require 'mkit/container/registry'

module MKIt
  # The containers of the runtime the daemon was configured with, asked when they are needed (the class that reads the
  # pods is made when the controller loads, before the runtime is configured).
  class RuntimeContainers
    def stats(id)
      MKIt::Container::Registry.api.containers.stats(id)
    end
  end

  # The CPU and memory of the pods that are running, for GET /metrics. It asks the runtime for each container (together,
  # `threads` at a time), keeps what it was told for `ttl` seconds, and gives up on what is not answered within
  # `timeout` seconds in all: a pod that could not be read is left out, never said as zero. MKIt::TtlCache is not used
  # because it holds one lock around the computation, which would make the readings one after the other.
  class PodStats
    # pods: [{ service:, pod:, container:, memory_limit_bytes: }]; containers: Container::Containers
    def initialize(containers:, ttl: 10, timeout: 2, threads: 8, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @containers = containers
      @ttl = ttl
      @timeout = timeout
      @threads = threads
      @clock = clock
      @kept = {}
      @lock = Mutex.new
      @start = 0
    end

    # [{ service:, pod:, cpu_seconds:, memory_bytes:, memory_limit_bytes: }], in the order of the pods
    def read(pods)
      forget_expired
      asked = pods.reject { |pod| pod[:container].to_s.empty? }
      readings = ask_together(asked)
      asked.each_with_index.filter_map do |pod, index|
        stats = readings[index]
        next if stats.nil?

        { service: pod[:service], pod: pod[:pod], cpu_seconds: stats.cpu_seconds, memory_bytes: stats.memory_bytes,
          memory_limit_bytes: pod[:memory_limit_bytes] }
      end
    end

    private

    def ask_together(asked)
      queue = Queue.new
      in_turn(asked.size).each { |index| queue << index }
      readings = {}
      workers = Array.new([@threads, asked.size].min) { Thread.new { work(queue, asked, readings) } }
      wait_for(workers)
      @lock.synchronize { readings.dup.tap { @start += readings.size } }
    end

    # Where the pods are asked from changes: a read that runs out of time drops the ones at the end, and the next one
    # starts after the ones this one read, so the same pods are not the ones that never show.
    def in_turn(count)
      (0...count).to_a.rotate(@lock.synchronize { @start } % [count, 1].max)
    end

    def work(queue, asked, readings)
      loop do
        index = begin
          queue.pop(true)
        rescue ThreadError
          break
        end
        stats = reading(asked[index][:container])
        @lock.synchronize { readings[index] = stats }
      end
    end

    # the whole read waits `timeout` seconds at most; the workers that are still on a container then are stopped
    def wait_for(workers)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @timeout
      workers.each { |worker| worker.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) }
      workers.each { |worker| worker.kill if worker.alive? }
    end

    def reading(container)
      kept(container) || fetch(container)
    end

    def fetch(container)
      stats = @containers.stats(container)
      return nil unless stats && (stats.cpu_seconds || stats.memory_bytes)

      @lock.synchronize { @kept[container] = [stats, @clock.call + @ttl] }
      stats
    rescue StandardError
      nil # the container went away, the runtime did not answer: it is left out of this reading and asked again next time
    end

    def kept(container)
      @lock.synchronize do
        stats, expires_at = @kept[container]
        stats if stats && @clock.call < expires_at
      end
    end

    def forget_expired
      @lock.synchronize { @kept.delete_if { |_, (_, expires_at)| @clock.call >= expires_at } }
    end
  end
end
