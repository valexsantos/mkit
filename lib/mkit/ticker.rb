# frozen_string_literal: true

module MKIt
  # Runs a block in a thread of its own, once every `interval` seconds, and does not let the thread die.
  #
  # The daemon loops (probes, supervisor, workflow timer, janitor) are what keeps it working by itself: a loop
  # that dies silently leaves nothing to notice it. A tick that raises, whatever the exception, is logged and the
  # next one runs; only SystemExit and signals go through (and Thread#kill, which `stop` uses, is not an exception).
  # A tick that never returns is not handled here: the calls it makes have their own timeouts.
  class Ticker
    # a tick may take as long as one call to the runtime (its client timeout), on top of the interval
    TICK_GRACE = 60
    # how many intervals without a tick before the loop counts as stuck
    TOLERANCE = 3

    attr_reader :name, :interval, :last_tick_at, :last_error

    # the block is the tick; interval in seconds
    def initialize(name:, interval:, clock: -> { Time.now }, &tick)
      @name = name
      @interval = interval
      @clock = clock
      @tick = tick
      @mutex = Mutex.new
      @wakeup = ConditionVariable.new
      @woken = false
    end

    def start
      @thread ||= Thread.new { loop_ticks }
    end

    def stop
      @thread&.kill
      @thread = nil
    end

    # Makes the next tick run now, instead of waiting for the rest of the interval (the interval is then what it
    # takes to notice what nothing woke it for). A wake that comes while a tick is running is not lost: the next
    # tick runs as soon as this one ends.
    def wake
      @mutex.synchronize do
        @woken = true
        @wakeup.signal
      end
    end

    def alive?
      !@thread.nil? && @thread.alive?
    end

    # Runs one tick now: never raises (except SystemExit / signals). Returns true when it did not fail.
    def tick
      @tick.call
      @last_error = nil
      true
    rescue SystemExit, SignalException
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      @last_error = e
      MKItLogger.error("#{@name} tick failed: #{e.class}: #{e.message}")
      false
    ensure
      @last_tick_at = @clock.call
    end

    # true when the last tick ended less than `within` seconds ago (a loop that is stuck or dead stops answering)
    def ticked_within?(within)
      !@last_tick_at.nil? && @clock.call - @last_tick_at <= within
    end

    # alive and ticking: its last tick is not older than a few intervals (plus the time a slow tick may take)
    def healthy?
      alive? && ticked_within?((@interval * TOLERANCE) + TICK_GRACE)
    end

    private

    def loop_ticks
      loop do
        tick
        pause
      end
    end

    # until the interval is over, or a wake
    def pause
      @mutex.synchronize do
        @wakeup.wait(@mutex, @interval) unless @woken
        @woken = false
      end
    end
  end
end
