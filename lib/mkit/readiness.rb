# frozen_string_literal: true

module MKIt
  # Whether the daemon can do its work now, as opposed to Health, which says whether its loops are alive. A daemon
  # whose runtime is down is alive but not ready: it answers, and what needs the runtime waits. Nobody should restart
  # it for that. It is not ready either while the pods were not brought in line with the runtime (the reconcile of the
  # epoch is not done): what it knows of them may be stale.
  class Readiness
    Check = Struct.new(:name, :ok, :since, :error)

    def self.of(system)
      new(runtime: system[:runtime_health])
    end

    # runtime: MKIt::RuntimeHealth
    def initialize(runtime:)
      @runtime = runtime
    end

    def checks
      [Check.new('runtime', @runtime.up?, @runtime.since, @runtime.last_error),
       Check.new('pods', @runtime.reconciled?, nil, nil)]
    end

    def ready?
      checks.all?(&:ok)
    end

    def to_h
      { 'ready' => ready?, 'checks' => checks.map { |c| check_h(c) } }
    end

    def to_s
      width = checks.map { |c| c.name.length }.max
      checks.map { |c| line(c, width) }.join("\n") << "\n"
    end

    private

    def check_h(check)
      { 'name' => check.name, 'ok' => check.ok, 'since' => check.since&.utc&.iso8601, 'error' => check.error&.message }
    end

    def line(check, width)
      since = check.since ? "since #{check.since.utc.iso8601}" : 'not yet'
      error = check.error && !check.ok ? " (#{check.error.message})" : ''
      "#{check.name.ljust(width)}  #{check.ok ? 'ok  ' : 'DOWN'}  #{since}#{error}"
    end
  end
end
