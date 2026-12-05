# frozen_string_literal: true

module MKIt
  # What the overview says of the database: where it is, how big, how it writes, what it holds (jobs and workflow runs)
  # and whether the file survives a reboot (a file in /tmp is gone with it, and with it every service, pod and lease).
  # What cannot be read is nil: a locked database is a fact of the overview, not a failure of it.
  class DatabaseStatus
    # directories that are emptied at boot or are in memory
    VOLATILE = %w[/tmp/ /var/tmp/ /dev/shm/ /run/ /private/tmp/].freeze

    # config: the connection of database.yml; the others are what is read from it, when asked (each one is called at
    # most once): journal_mode, size(path), jobs and runs (counts by status), oldest_processing (a time or nil)
    # rubocop:disable Metrics/ParameterLists -- each one is a different source, injected to be tested
    def initialize(config:, journal_mode:, jobs:, runs:, oldest_processing:, size: ->(path) { File.size?(path) }, now: -> { Time.now })
      @config = config.to_h.transform_keys(&:to_s)
      @journal_mode = journal_mode
      @jobs = jobs
      @runs = runs
      @oldest_processing = oldest_processing
      @size = size
      @now = now
    end
    # rubocop:enable Metrics/ParameterLists

    # The database of this daemon, as ActiveRecord has it.
    def self.current(now: -> { Time.now })
      new(
        config: current_config,
        journal_mode: -> { ActiveRecord::Base.connection.select_value('PRAGMA journal_mode') },
        jobs: -> { MkitJob.group(:status).count },
        runs: -> { WorkflowRun.group(:status).count },
        oldest_processing: -> { MkitJob.where(status: 'PROCESSING').minimum(:updated_at) },
        now: now
      )
    end

    def self.current_config
      ActiveRecord::Base.connection_db_config.configuration_hash
    rescue StandardError
      {}
    end

    def to_h
      {
        'adapter' => adapter, 'path' => path, 'bytes' => bytes(path), 'wal_bytes' => bytes("#{path}-wal"),
        'journal_mode' => sqlite? ? read(@journal_mode) : nil, 'volatile' => volatile?,
        'jobs' => read(@jobs), 'oldest_processing_seconds' => oldest_processing_seconds, 'workflow_runs' => read(@runs)
      }
    end

    private

    def adapter
      @config['adapter']
    end

    def sqlite?
      adapter.to_s.start_with?('sqlite')
    end

    # the file of an SQLite database; nil for any other
    def path
      file = @config['database'].to_s
      sqlite? && !file.empty? ? file : nil
    end

    def bytes(file)
      file && read(-> { @size.call(file) })
    end

    def volatile?
      return false unless sqlite?

      path == ':memory:' || VOLATILE.any? { |dir| File.expand_path(path.to_s).start_with?(dir) }
    end

    def oldest_processing_seconds
      since = read(@oldest_processing)
      since && (@now.call - since).to_i
    end

    def read(source)
      source.call
    rescue StandardError
      nil
    end
  end
end
