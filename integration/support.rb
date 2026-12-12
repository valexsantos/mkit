# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path('../lib', __dir__)
$LOAD_PATH.unshift __dir__

require 'minitest/autorun'
require 'securerandom'
require 'timeout'
require 'mkit/ctypes'
require 'mkit/container/registry'
require 'mkit/container/spec'

# Integration tests run against a real daemon, never the host's (Docker: docker-compose.integration.yml; Podman: the
# test VM). MKIT_RUNTIME selects the runtime (docker, the default, or podman) and MKIT_SOCKET its socket
# (MKIT_DOCKER_SOCKET is the older name). Everything a test creates is named mkit-it-* and removed afterwards.
module Integration
  IMAGE = 'alpine:3.20'
  # exits with 3 when stopped (sleep alone, as pid 1, ignores SIGTERM and docker kills it after 10s)
  LOOP = %q(sh -c 'trap "exit 3" TERM; while true; do sleep 1; done')

  # what Container::Spec reads from a Service
  FakeService = Struct.new(:image, :service_config, :volume, :command, :pods_network, :my_dns, :resource,
                           keyword_init: true)
  FakeEnv = Struct.new(:ctype, :key, :value)
  FakeVolume = Struct.new(:name, :path)

  def self.runtime
    ENV['MKIT_RUNTIME'] || 'docker'
  end

  def self.socket
    ENV['MKIT_SOCKET'] || ENV['MKIT_DOCKER_SOCKET']
  end

  def self.api
    @api ||= MKIt::Container::Registry.configure(runtime: runtime, socket: socket)
  end

  # Helpers for the tests: unique names, spec builder and cleanup of what was created.
  module Helpers
    def api
      Integration.api
    end

    def containers
      api.containers
    end

    def networks
      api.networks
    end

    def volumes
      api.volumes
    end

    def unique(kind)
      name = "mkit-it-#{kind}-#{SecureRandom.hex(4)}"
      created[kind] << name
      name
    end

    def spec(command: LOOP, network: nil, env: [], binds: [], name: unique(:containers), image: IMAGE)
      service = FakeService.new(image: image, command: command, pods_network: network, service_config: env,
                                volume: binds)
      MKIt::Container::Spec.new(name: name, service: service)
    end

    # runs a container; returns its id
    def start_container(**options)
      containers.run(spec(**options))
    end

    # polls until the block returns something truthy
    def eventually(timeout: 15, message: 'condition not met')
      Timeout.timeout(timeout) do
        loop do
          value = yield
          return value if value

          sleep 0.2
        end
      end
    rescue Timeout::Error
      flunk message
    end

    def created
      @created ||= Hash.new { |h, k| h[k] = [] }
    end

    def teardown
      created[:containers].each { |n| safely { containers.remove(n) } }
      created[:networks].each { |n| safely { networks.remove(n) } }
      created[:volumes].each { |n| safely { volumes.remove(n) } }
      super
    end

    def safely
      yield
    rescue MKIt::Container::Error
      nil
    end
  end
end

Minitest::Spec.include Integration::Helpers
