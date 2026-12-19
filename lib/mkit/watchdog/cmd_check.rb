# frozen_string_literal: true

require 'timeout'
require 'mkit/container/errors'
require 'mkit/watchdog/result'

module MKIt
  module Watchdog
    # Probe that runs a command inside the pod container: exit code 0 is a success.
    class CmdCheck
      def initialize(containers:)
        @containers = containers
      end

      def call(pod, probe)
        Timeout.timeout(probe.timeout) { @containers.exec(pod.name, probe.command) }
        Result.pass
      rescue Timeout::Error
        Result.fail("command timed out after #{probe.timeout}s")
      rescue Container::RuntimeDown
        raise # the runtime is away: that is not the pod failing
      rescue Container::Error => e
        Result.fail("command failed: #{e.message}")
      end
    end
  end
end
