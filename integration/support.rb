# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path('../lib', __dir__)
$LOAD_PATH.unshift __dir__

require 'minitest/autorun'
require 'securerandom'
require 'timeout'
require 'mkit/ctypes'
require 'mkit/container/docker/api'
require 'mkit/container/spec'

# Integration tests run against a real Docker daemon (see docker-compose.integration.yml), never the host's:
# MKIT_DOCKER_SOCKET selects the socket. Everything a test creates is named mkit-it-* and removed afterwards.
module Integration
  IMAGE = 'alpine:3.20'
  # exits with 3 when stopped (sleep alone, as pid 1, ignores SIGTERM and docker kills it after 10s)
  LOOP = %q(sh -c 'trap "exit 3" TERM; while true; do sleep 1; done')

  # what Container::Spec reads from a Service
  FakeService = Struct.new(:image, :service_config, :volume, :command, :pods_network, :my_dns, :resource,
                           keyword_init: true)
  FakeEnv = Struct.new(:ctype, :key, :value)
  FakeVolume = Struct.new(:name, :path)

  def self.api
    @api ||= MKIt::Container::Docker::Api.build(socket: ENV['MKIT_DOCKER_SOCKET'])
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
