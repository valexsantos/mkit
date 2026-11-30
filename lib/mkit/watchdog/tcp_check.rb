# frozen_string_literal: true

require 'socket'
require 'mkit/watchdog/result'

module MKIt
  module Watchdog
    # Probe that opens a tcp connection to a port of the pod: a connection that is accepted is a success.
    # For what does not speak http (databases, caches, queues). The pod address is reachable from the host.
    class TcpCheck
      # (host, port, timeout) -> connects and closes, raises when it cannot
      DEFAULT_CONNECTOR = ->(host, port, timeout) { Socket.tcp(host, port, connect_timeout: timeout, &:close) }

      FAILURES = [SystemCallError, SocketError, IOError, Timeout::Error].freeze

      def initialize(connector: DEFAULT_CONNECTOR)
        @connector = connector
      end

      def call(pod, probe)
        return Result.fail('the pod has no ip') if pod.ip.to_s.empty?

        @connector.call(pod.ip, probe.port, probe.timeout)
        Result.pass
      rescue *FAILURES => e
        Result.fail("tcp port #{probe.port} failed: #{e.message}")
      end
    end
  end
end
