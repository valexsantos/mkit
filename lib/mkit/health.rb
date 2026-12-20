# frozen_string_literal: true

module MKIt
  # Whether the daemon loops (MKIt::Ticker) are still ticking. The loops are what keeps the daemon working by
  # itself, so one that is stuck or dead has to be visible: GET /mkit/health answers with this report.
  class Health
    Line = Struct.new(:name, :healthy, :last_tick_at, :last_error)

    # the components of the daemon that run in a Ticker (registered in MKIt::System)
    LOOPS = %i[runtime_health watchdog supervisor workflow_timer workflow_janitor job_manager job_janitor collector autoscaler].freeze

    def self.of(system)
      new(LOOPS.flat_map { |name| tickers_of(name, system[name]) }.to_h)
    end

    # a component with several threads (the job manager) is listed as name_1, name_2...
    def self.tickers_of(name, component)
      return [[name.to_s, component.ticker]] unless component.respond_to?(:tickers)

      component.tickers.each_with_index.map { |ticker, index| ["#{name}_#{index + 1}", ticker] }
    end

    # loops: { 'watchdog' => ticker, ... }
    def initialize(loops)
      @loops = loops
    end

    def lines
      @loops.map do |name, ticker|
        Line.new(name, ticker.healthy?, ticker.last_tick_at, ticker.last_error)
      end
    end

    def healthy?
      lines.all?(&:healthy)
    end

    # the same report for /api/v1: { 'healthy' => bool, 'loops' => [{ 'name', 'healthy', 'last_tick_at', 'last_error' }] }
    def to_h
      {
        'healthy' => healthy?,
        'loops' => lines.map do |l|
          { 'name' => l.name, 'healthy' => l.healthy, 'last_tick_at' => l.last_tick_at&.utc&.iso8601,
            'last_error' => l.last_error&.message }
        end
      }
    end

    def to_s
      width = @loops.keys.map(&:length).max.to_i
      lines.map { |line| format_line(line, width) }.join("\n") << "\n"
    end

    private

    def format_line(line, width)
      tick = line.last_tick_at ? "last tick #{line.last_tick_at.utc.iso8601}" : 'never ticked'
      error = line.last_error ? " (last error: #{line.last_error.message})" : ''
      "#{line.name.ljust(width)}  #{line.healthy ? 'ok     ' : 'STUCK  '}  #{tick}#{error}"
    end
  end
end
