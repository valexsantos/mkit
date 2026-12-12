# frozen_string_literal: true

require 'mkit/container/docker/api'
require 'mkit/container/podman/api'

module MKIt
  module Container
    # Holds the Api of the configured runtime.
    module Registry
      DEFAULT_RUNTIME = 'docker'

      BUILDERS = {
        'docker' => ->(socket) { Docker::Api.build(socket: socket) },
        'podman' => ->(socket) { Podman::Api.build(socket: socket) }
      }.freeze

      class << self
        def api
          @api ||= build(nil, nil)
        end

        # the name of the configured runtime (docker when none is configured)
        def runtime
          @runtime || DEFAULT_RUNTIME
        end

        # Selects the runtime (and its socket) used by .api.
        def configure(runtime: nil, socket: nil)
          @api = build(runtime, socket)
        end

        # Reads mkit.container.{runtime,socket}.
        def configure_from(config)
          container = config['container']
          configure(runtime: container&.dig('runtime'), socket: container&.dig('socket'))
        end

        private

        def build(runtime, socket)
          name = (runtime || DEFAULT_RUNTIME).to_s
          builder = BUILDERS[name] or raise Error, "unsupported container runtime '#{name}'"
          api = builder.call(socket)
          @runtime = name
          api
        end
      end
    end
  end
end
