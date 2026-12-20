# frozen_string_literal: true

require 'mkit/collector/settings'
require 'mkit/container/registry'
require 'mkit/quantity'
require 'mkit/ticker'

module MKIt
  # Reads what the live pods use (CPU, memory, the throttling the daemon was told to read) every `interval` seconds and
  # keeps the last `window` seconds of it, in memory: GET /metrics and what scales a service only read from here, none
  # of them goes to the runtime. The history is for whoever scrapes /metrics (Prometheus); nothing is written to the
  # database, and what the daemon held is gone with it (the rates need two readings: half a minute to have them again).
  #
  # What could not be read is left out, never said as zero: a pod that is gone or whose runtime does not answer has no
  # reading, and a reading older than three intervals is not given (it would pass for current).
  class Collector
    # the containers of the runtime the daemon was configured with, asked when they are needed (the collector is made
    # before the runtime is configured)
    class RuntimeContainers
      def stats(id)
        MKIt::Container::Registry.api.containers.stats(id)
      end
    end

    # a live pod to read, with what its service asks for (nil: nothing)
    Target = Struct.new(:service, :pod, :container, :cpu_request_cores, :cpu_limit_cores, :memory_request_bytes,
                        :memory_limit_bytes, :ready_at, keyword_init: true)
    # what the pod uses: cpu_seconds is a counter, cpu_cores its rate over the rate window (nil without two readings)
    Reading = Struct.new(:service, :pod, :container, :cpu_seconds, :memory_bytes, :cpu_cores, :cpu_request_cores,
                         :cpu_limit_cores, :memory_request_bytes, :memory_limit_bytes, :periods, :throttled_periods,
                         :throttled_seconds, :ready_at, keyword_init: true)
    Sample = Struct.new(:at, :stats)

    # a reading is current for this many intervals
    STALE_AFTER = 3
    MEBIBYTE = 1024 * 1024

    # containers: what answers stats(id) (Container::Containers); services: what gives the services with their live pods;
    # clock: seconds, only the difference of two answers matters
    # rubocop:disable Metrics/ParameterLists -- each one is a different source of the picture, injected to be tested
    def initialize(containers:, services: -> { ::Service.all.to_a }, settings: Collector.settings,
                   clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, threads: 8, timeout: 2)
      @containers = containers
      @services = services
      @settings = settings
      @clock = clock
      @threads = threads
      @timeout = timeout
      @lock = Mutex.new
      @targets = {}
      @samples = {}
      @last_read_at = nil
      @start = 0
    end
    # rubocop:enable Metrics/ParameterLists

    def ticker
      @ticker ||= Ticker.new(name: 'collector', interval: @settings.dig('interval')) { collect }
    end

    def start
      ticker.start
    end

    def stop
      ticker.stop
    end

    # One tick: reads the live pods together (`threads` at a time, `timeout` seconds in all) and keeps what it read.
    def collect
      targets = targets_of(@services.call)
      results = read_together(targets)
      @lock.synchronize { store(targets, results) }
      nil
    end

    # [Reading] of the pods read lately
    def readings
      @lock.synchronize do
        @targets.values.filter_map { |target| reading_of(target) }
      end
    end

    # seconds since a tick read (nil before the first)
    def age
      @lock.synchronize { @last_read_at && @clock.call - @last_read_at }
    end

    # the CPU the pods of a service use over what they requested (1.0: all of it); only the pods that have a rate and a
    # request count. nil when none does: a percentage of nothing. ready_since (a Time): only the pods that were ready by
    # then count (a pod that just started has not settled), and one that is not ready does not.
    def utilization(service, ready_since: nil)
      counted = readings.select do |r|
        r.service == service && r.cpu_cores && r.cpu_request_cores && (ready_since.nil? || (r.ready_at && r.ready_at <= ready_since))
      end
      requested = counted.sum(&:cpu_request_cores)
      requested.positive? ? counted.sum(&:cpu_cores) / requested : nil
    end

    private

    def targets_of(services)
      services.flat_map do |srv|
        resource = srv.resource
        srv.pod.select(&:live?).reject { |pod| pod.pod_id.to_s.empty? }.map do |pod|
          Target.new(service: srv.name, pod: pod.name, container: pod.pod_id,
                     cpu_request_cores: cores(resource&.cpu_requests), cpu_limit_cores: cores(resource&.cpu_limits),
                     memory_request_bytes: bytes(resource&.memory_requests), memory_limit_bytes: bytes(resource&.memory_limits),
                     ready_at: pod.ready_at)
        end
      end
    end

    # nil for nothing, and for 0 (the runtime reads 0 as no limit)
    def cores(quantity)
      millicores = MKIt::Quantity.millicores(quantity)
      millicores / 1000.0 if millicores&.positive?
    end

    def bytes(quantity)
      mebibytes = MKIt::Quantity.mebibytes(quantity)
      mebibytes * MEBIBYTE if mebibytes&.positive?
    end

    # { index of the target => Sample }, of what was read within the timeout
    def read_together(targets)
      queue = Queue.new
      in_turn(targets.size).each { |index| queue << index }
      results = {}
      workers = Array.new([@threads, targets.size].min) { Thread.new { work(queue, targets, results) } }
      wait_for(workers)
      @lock.synchronize { results.dup.tap { @start += results.size } }
    end

    # Where the pods are read from changes: a read that runs out of time drops the ones at the end, and the next one
    # starts after the ones this one read, so the same pods are not the ones that never show.
    def in_turn(count)
      (0...count).to_a.rotate(@lock.synchronize { @start } % [count, 1].max)
    end

    def work(queue, targets, results)
      loop do
        index = begin
          queue.pop(true)
        rescue ThreadError
          break
        end
        sample = read(targets[index].container)
        @lock.synchronize { results[index] = sample } if sample
      end
    end

    def read(container)
      stats = @containers.stats(container)
      stats && (stats.cpu_seconds || stats.memory_bytes) ? Sample.new(@clock.call, stats) : nil
    rescue StandardError
      nil # the container went away, the runtime did not answer: it has no reading this time and is asked again next
    end

    # the workers that are still on a container when the time is out are stopped
    def wait_for(workers)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @timeout
      workers.each { |worker| worker.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) }
      workers.each { |worker| worker.kill if worker.alive? }
    end

    def store(targets, results)
      now = @clock.call
      @targets = targets.to_h { |target| [target.container, target] }
      @samples.select! { |container, _| @targets.key?(container) }
      results.each { |index, sample| keep(targets[index].container, sample, now) }
      @last_read_at = now if targets.empty? || !results.empty?
    end

    def keep(container, sample, now)
      series = (@samples[container] ||= [])
      series.clear if series.any? && counter_went_down?(series, sample)
      series << sample
      series.shift while series.first.at < now - @settings.dig('window')
    end

    # compared with the last reading that had a CPU (one with the memory alone may sit between)
    def counter_went_down?(series, sample)
      last = series.reverse_each.find { |kept| kept.stats.cpu_seconds }
      last && sample.stats.cpu_seconds && sample.stats.cpu_seconds < last.stats.cpu_seconds
    end

    def reading_of(target)
      series = @samples[target.container]
      latest = series&.last
      return nil if latest.nil? || @clock.call - latest.at > STALE_AFTER * @settings.dig('interval')

      stats = latest.stats
      Reading.new(**target.to_h, cpu_seconds: stats.cpu_seconds, memory_bytes: stats.memory_bytes,
                  cpu_cores: rate(series), periods: stats.periods, throttled_periods: stats.throttled_periods,
                  throttled_seconds: stats.throttled_seconds)
    end

    # the CPU in use over the last rate_window seconds
    def rate(series)
      latest = series.last
      first = series.find { |sample| sample.at >= latest.at - @settings.dig('rate_window') }
      return nil if first.equal?(latest) || first.stats.cpu_seconds.nil? || latest.stats.cpu_seconds.nil?

      used = latest.stats.cpu_seconds - first.stats.cpu_seconds
      used.negative? ? nil : used / (latest.at - first.at)
    end
  end
end
