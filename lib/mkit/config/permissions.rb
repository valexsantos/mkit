# frozen_string_literal: true

require 'fileutils'

module MKIt
  module Config
    # The files of a configuration directory that hold secrets (on the server, the ids of the clients that may use the
    # API and the private key; on the client, its own id) are for their owner only. A directory or a file that MKIt creates is made that way; the ones that
    # already exist are not changed behind the back of the user: they are reported at startup.
    module Permissions
      SECRET_FILES = %w[mkit_config.yml mkit.key mkit.pem].freeze
      CLIENT_SECRET_FILES = %w[mkitc_config.yml].freeze

      def self.create_dir(path)
        FileUtils.mkdir_p(path, mode: 0o700)
      end

      def self.restrict(path)
        File.chmod(0o600, path)
      end

      # the secret files of `dir` that the group or others can read, or write
      def self.open_files(dir, secret_files = SECRET_FILES)
        secret_files.map { |name| File.join(dir, name) }
                    .select { |path| File.exist?(path) && (File.stat(path).mode & 0o077).positive? }
      end

      def self.warn_about(dir, logger, secret_files = SECRET_FILES)
        files = open_files(dir, secret_files)
        return if files.empty?

        logger.warn("these files hold secrets and can be read by other users: #{files.join(', ')}. " \
                    "Run `chmod 600 #{files.join(' ')}`")
      end
    end
  end
end
