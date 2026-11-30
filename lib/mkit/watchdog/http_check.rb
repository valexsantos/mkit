# frozen_string_literal: true

require 'net/http'
require 'mkit/watchdog/result'

module MKIt
  module Watchdog
    # Probe that requests an http path of the pod: any 2xx / 3xx answer is a success.
    # The pod address is reachable from the host (it is in the MKIt network).
    class HttpCheck
      # (host, port, path, timeout) -> status code
      DEFAULT_FETCHER = lambda do |host, port, path, timeout|
        Net::HTTP.start(host, port, open_timeout: timeout, read_timeout: timeout) { |http| http.get(path).code.to_i }
      end

      FAILURES = [SystemCallError, SocketError, IOError, Timeout::Error, Net::OpenTimeout, Net::ReadTimeout].freeze

      def initialize(fetcher: DEFAULT_FETCHER)
        @fetcher = fetcher
      end

      def call(pod, probe)
        return Result.fail('the pod has no ip') if pod.ip.to_s.empty?

        code = @fetcher.call(pod.ip, probe.port, probe.path, probe.timeout)
        code.between?(200, 399) ? Result.pass : Result.fail("http #{probe.path} answered #{code}")
      rescue *FAILURES => e
        Result.fail("http #{probe.path} failed: #{e.message}")
      end
    end
  end
end
