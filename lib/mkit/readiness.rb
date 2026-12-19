# frozen_string_literal: true

module MKIt
  # Whether the daemon can do its work now, as opposed to Health, which says whether its loops are alive. A daemon
  # whose runtime is down is alive but not ready: it answers, and what needs the runtime waits. Nobody should restart
  # it for that. It is not ready either while the pods were not brought in line with the runtime (the reconcile of the
  # epoch is not done): what it knows of them may be stale.
  class Readiness
    Check = Struct.new(:name, :ok, :since, :error)

    # the one of this daemon
    def self.current
      of(MKIt::System)
    end

    def self.of(system)
      new(runtime: system[:runtime_health], waiting: -> { MkitJob.where(status: 'READY').count })
    end

    # runtime: MKIt::RuntimeHealth; waiting: how many jobs are in the queue (they wait for the daemon to be ready)
    def initialize(runtime:, waiting: -> { 0 })
      @runtime = runtime
      @waiting = waiting
    end

    # how many requests are in the queue, waiting for the daemon to be ready (0 when it is: they run at once)
    def waiting
      ready? ? 0 : @waiting.call
    end

    def checks
      [Check.new('runtime', @runtime.up?, @runtime.since, @runtime.last_error),
       Check.new('pods', @runtime.reconciled?, nil, nil)]
    end

    def ready?
      checks.all?(&:ok)
    end

    def to_h
      { 'ready' => ready?, 'waiting' => waiting, 'checks' => checks.map { |c| check_h(c) } }
    end

    def to_s
      width = checks.map { |c| c.name.length }.max
      lines = checks.map { |c| line(c, width) }
      lines << "#{waiting} request(s) waiting" unless ready?
      "#{lines.join("\n")}\n"
    end

    # the one line `mkit ps` and the dashboard say when what they show may not be so
    def notice
      return if ready?

      "container runtime not ready: the state below is unknown. #{waiting} request(s) waiting"
    end

    private

    def check_h(check)
      { 'name' => check.name, 'ok' => check.ok, 'since' => check.since&.utc&.iso8601, 'error' => check.error&.message }
    end

    def line(check, width)
      since = check.since ? "since #{check.since.utc.iso8601}" : ''
      error = check.error && !check.ok ? " (#{check.error.message})" : ''
      "#{check.name.ljust(width)}  #{check.ok ? 'ok  ' : 'DOWN'}  #{since}#{error}".rstrip
    end
  end
end
