# frozen_string_literal: true

require 'mkit/container/docker/api'
require 'mkit/container/podman/api'

module MKIt
  module Container
    # Holds the Api of the configured runtime.
    module Registry
      DEFAULT_RUNTIME = 'docker'

      BUILDERS = {
        'docker' => ->(socket, throttling) { Docker::Api.build(socket: socket, throttling: throttling) },
        'podman' => ->(socket, throttling) { Podman::Api.build(socket: socket, throttling: throttling) }
      }.freeze

      class << self
        def api
          @api ||= build(nil, nil, :calculated)
        end

        # the name of the configured runtime (docker when none is configured)
        def runtime
          @runtime || DEFAULT_RUNTIME
        end

        # Selects the runtime (and its socket) used by .api. throttling: :cgroup makes it read the CPU throttling of a
        # container from its cgroup (see Containers#stats).
        def configure(runtime: nil, socket: nil, throttling: :calculated)
          @api = build(runtime, socket, throttling)
        end

        # Reads mkit.container.{runtime,socket} and mkit.collector.throttling.
        def configure_from(config)
          container = config['container']
          configure(runtime: container&.dig('runtime'), socket: container&.dig('socket'),
                    throttling: config.dig('collector', 'throttling').to_s == 'cgroup' ? :cgroup : :calculated)
        end

        private

        def build(runtime, socket, throttling)
          name = (runtime || DEFAULT_RUNTIME).to_s
          builder = BUILDERS[name] or raise Error, "unsupported container runtime '#{name}'"
          api = builder.call(socket, throttling)
          @runtime = name
          api
        end
      end
    end
  end
end
