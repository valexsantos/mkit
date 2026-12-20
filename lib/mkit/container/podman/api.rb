# frozen_string_literal: true

require 'mkit/container/docker/api'
require 'mkit/container/podman/mapper'
require 'mkit/container/podman/containers'
require 'mkit/container/podman/networks'

module MKIt
  module Container
    module Podman
      # rootful Podman: its socket is the one of podman.socket
      DEFAULT_SOCKET = '/run/podman/podman.sock'

      # Container runtime backed by the Docker compatible API of Podman.
      module Api
        def self.build(socket: nil, throttling: :calculated)
          Docker::Api.build(socket: socket, mapper: Mapper, containers: Containers,
                           networks: Networks, default_socket: DEFAULT_SOCKET, throttling: throttling)
        end
      end
    end
  end
end
