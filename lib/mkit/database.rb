# frozen_string_literal: true

require 'fileutils'
require 'active_support'

module MKIt
  # How mkitd connects to its database.
  module Database
    # how long a write waits for another one to finish before it fails (SQLite lets one writer in at a time)
    BUSY_TIMEOUT_MS = 5000

    # The connection configuration of database.yml, ready to use. With SQLite a connection that finds the database busy
    # fails at once ("database is locked") unless it has a timeout, and the job manager writes from several threads: a
    # job whose status cannot be written stays PROCESSING and holds its service. The file may set its own `timeout`.
    def self.connection_config(config)
      config = config.to_h.transform_keys(&:to_s)
      return config unless config['adapter'].to_s.start_with?('sqlite')

      { 'timeout' => BUSY_TIMEOUT_MS }.merge(config)
    end

    # What a connection does when it finds the database busy: it tries again every few milliseconds until `timeout_ms`
    # has passed, and then gives up ("database is locked").
    #
    # It is a handler in Ruby, not the `busy_timeout` of SQLite: that one sleeps in C holding the Ruby VM lock (the
    # sqlite3 gem does not release it), so the thread that holds the write lock cannot run, nor commit, until the one
    # that waits gives up: a writer that needs 0.2 s made the others fail after the whole timeout.
    class BusyHandler
      PAUSE = 0.005

      def initialize(timeout_ms, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, pause: PAUSE)
        @timeout = timeout_ms / 1000.0
        @clock = clock
        @pause = pause
        @started = nil
      end

      # count: how many times SQLite asked for this statement, 0 the first. true: try again.
      def call(count)
        @started = @clock.call if count.zero?
        return false if @clock.call - @started >= @timeout

        sleep(@pause)
        true
      end
    end

    # Makes the connections of the SQLite adapter wait with a BusyHandler (the `timeout` of the configuration).
    module BusyWait
      def configure_connection
        super
        timeout = @config[:timeout]
        @raw_connection.busy_handler(BusyHandler.new(Integer(timeout))) if timeout
      end
    end

    ActiveSupport.on_load(:active_record_sqlite3adapter) { prepend MKIt::Database::BusyWait }

    # SQLite creates the file but not the directory it lives in: a new install has no /var/lib/mkit yet.
    def self.ensure_directory(config)
      config = config.to_h.transform_keys(&:to_s)
      file = config['database'].to_s
      return unless config['adapter'].to_s.start_with?('sqlite') && !file.empty? && !file.start_with?(':')

      FileUtils.mkdir_p(File.dirname(file))
    end
  end
end
