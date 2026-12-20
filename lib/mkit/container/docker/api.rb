# frozen_string_literal: true

require 'mkit/container/api'
require 'mkit/container/http/unix_client'
require 'mkit/container/docker/containers'
require 'mkit/container/docker/networks'
require 'mkit/container/docker/volumes'
require 'mkit/container/docker/events'
require 'mkit/container/docker/images'
require 'mkit/container/docker/system'

module MKIt
  module Container
    module Docker
      DEFAULT_SOCKET = '/var/run/docker.sock'

      # Container runtime backed by the Docker Engine API.
      module Api
        # mapper, containers and networks: what a runtime that speaks this API differently swaps (see Podman::Api)
        def self.build(socket: nil, mapper: Mapper, containers: Containers, networks: Networks,
                       default_socket: DEFAULT_SOCKET, throttling: :calculated)
          client = Http::UnixClient.new(socket: socket || default_socket)
          Container::Api.new(containers: containers.new(client, mapper: mapper, throttling: throttling),
                             networks: networks.new(client, mapper: mapper),
                             volumes: Volumes.new(client, mapper: mapper), events: Events.new(client, mapper: mapper),
                             images: Images.new(client, mapper: mapper), system: System.new(client, mapper: mapper))
        end
      end
    end
  end
end
