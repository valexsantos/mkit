# frozen_string_literal: true

require 'fileutils'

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

    # SQLite creates the file but not the directory it lives in: a new install has no /var/lib/mkit yet.
    def self.ensure_directory(config)
      config = config.to_h.transform_keys(&:to_s)
      file = config['database'].to_s
      return unless config['adapter'].to_s.start_with?('sqlite') && !file.empty? && !file.start_with?(':')

      FileUtils.mkdir_p(File.dirname(file))
    end
  end
end
