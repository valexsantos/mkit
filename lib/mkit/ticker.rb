# frozen_string_literal: true

module MKIt
  # Runs a block in a thread of its own, once every `interval` seconds, and does not let the thread die.
  #
  # The daemon loops (probes, supervisor, workflow timer, janitor) are what keeps it working by itself: a loop
  # that dies silently leaves nothing to notice it. A tick that raises, whatever the exception, is logged and the
  # next one runs; only SystemExit and signals go through (and Thread#kill, which `stop` uses, is not an exception).
  # A tick that never returns is not handled here: the calls it makes have their own timeouts.
  class Ticker
    attr_reader :name, :last_tick_at, :last_error

    # the block is the tick; interval in seconds
    def initialize(name:, interval:, clock: -> { Time.now }, &tick)
      @name = name
      @interval = interval
      @clock = clock
      @tick = tick
    end

    def start
      @thread ||= Thread.new { loop_ticks }
    end

    def stop
      @thread&.kill
      @thread = nil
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

    private

    def loop_ticks
      loop do
        tick
        sleep(@interval)
      end
    end
  end
end
