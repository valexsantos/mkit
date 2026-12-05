# frozen_string_literal: true

require 'net/http'
require 'socket'

module MKIt
  # The client could not reach the server (not running, wrong address, network down). The message is meant to be
  # printed as it is, without a trace.
  class ConnectionFailed < StandardError
    REASONS = {
      Errno::ECONNREFUSED => 'connection refused',
      Errno::EHOSTUNREACH => 'host unreachable',
      Errno::ENETUNREACH => 'network unreachable',
      Errno::ETIMEDOUT => 'connection timed out',
      Net::OpenTimeout => 'connection timed out',
      SocketError => 'unknown host',
      Errno::ENOENT => 'socket not found'
    }.freeze

    # Runs the block (the one that connects) and turns the errors of a connection that could not be made.
    def self.wrap(server_url)
      yield
    rescue *REASONS.keys => e
      raise build(server_url, REASONS.find { |klass, _| e.is_a?(klass) }.last)
    end

    # A websocket does not raise: it reports the name of the exception ("Errno::ECONNREFUSED"). nil when the error is
    # something else.
    def self.from_name(server_url, name)
      reason = REASONS.find { |klass, _| klass.name == name.to_s }&.last
      reason && build(server_url, reason)
    end

    def self.build(server_url, reason)
      new("cannot connect to mkit server at #{server_url} - is it running? (#{reason})")
    end
  end
end
