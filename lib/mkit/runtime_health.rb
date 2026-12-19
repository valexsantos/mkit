# frozen_string_literal: true

require 'mkit/ticker'
require 'mkit/container/errors'

module MKIt
  # Whether the container runtime (Docker, Podman) answers, and what changed: the runtime may not be up when the daemon
  # starts (systemd does not wait for it), and it may go away and come back.
  #
  # It asks the runtime (probe) every `interval` seconds. It is down after `down_after` failures in a row (one that
  # fails alone is not a change), and up again at the first answer. The state starts down: nothing is known until the
  # runtime answers.
  #
  # An epoch is a period in which the runtime is up: each time it comes back, or when the daemon knows that it was away
  # (the event stream dropped and it answers again), a new one opens. Whatever starts working in an epoch checks
  # `current?(epoch)` before it takes its result as good: the result of an epoch that is over was read from a runtime
  # that is not the same anymore.
  #
  # Those who must react subscribe (on_up, on_down) and are told with the epoch. They are called in the thread of the
  # probe: one that takes time must start a thread of its own.
  class RuntimeHealth
    INTERVAL = 5
    DOWN_AFTER = 2

    attr_reader :epoch, :since, :last_error

    # probe: answers (anything) when the runtime does, raises Container::Error when it does not
    def initialize(probe:, interval: INTERVAL, down_after: DOWN_AFTER, clock: -> { Time.now })
      @probe = probe
      @down_after = down_after
      @clock = clock
      @mutex = Mutex.new
      @up = false
      @epoch = 0
      @reconciled_epoch = nil
      @failures = 0
      @on_up = []
      @on_down = []
      @ticker = Ticker.new(name: 'runtime_health', interval: interval) { check }
    end

    attr_reader :ticker

    def start
      @ticker.start
    end

    def stop
      @ticker.stop
    end

    def up?
      @up
    end

    def on_up(&block)
      @on_up << block
    end

    def on_down(&block)
      @on_down << block
    end

    # a result that belongs to an epoch counts only while that epoch is the one in course
    def current?(epoch)
      @up && epoch == @epoch
    end

    # One probe. Called by the ticker; also when something needs to know now (e.g. the event stream dropped).
    # true when the runtime answered.
    def check
      @probe.call
      answered
      true
    rescue Container::Error => e
      failed(e)
      false
    end

    # Asks the runtime now, and only that: nothing is counted or changed. For who must not act on a failure before knowing
    # whether the runtime is there (the probes have not yet said it is away).
    def answers?
      @probe.call
      true
    rescue Container::Error
      false
    end

    # The pods were brought in line with the runtime in this epoch (the reconcile is done). The result of an epoch that
    # is over does not count.
    def reconciled(epoch)
      @mutex.synchronize { @reconciled_epoch = epoch if @up && epoch == @epoch }
    end

    def reconciled?
      @mutex.synchronize { @up && @reconciled_epoch == @epoch }
    end

    # The runtime is known to have been away although the probes did not see it (a quick restart): a new epoch.
    # nil while it is down: the next answer opens one.
    def new_epoch
      opened = @mutex.synchronize do
        next nil unless @up

        @epoch += 1
      end
      return unless opened

      MKItLogger.warn("container event stream lost while the runtime answers: new epoch #{opened}")
      notify(@on_up, opened)
      opened
    end

    private

    def answered
      @failures = 0
      opened = @mutex.synchronize do
        next nil if @up

        @up = true
        @since = @clock.call
        @last_error = nil
        @epoch += 1
      end
      return unless opened

      MKItLogger.info("container runtime is up: epoch #{opened}")
      notify(@on_up, opened)
    end

    def failed(error)
      @last_error = error
      @failures += 1
      closed = @mutex.synchronize do
        next nil unless @up && @failures >= @down_after

        @up = false
        @since = @clock.call
        @epoch
      end
      return unless closed

      MKItLogger.warn("container runtime is away: #{error.message}")
      notify(@on_down, closed)
    end

    def notify(listeners, epoch)
      listeners.each do |listener|
        listener.call(epoch)
      rescue StandardError => e
        MKItLogger.error("runtime health listener failed: #{e.class}: #{e.message}")
      end
    end
  end
end
