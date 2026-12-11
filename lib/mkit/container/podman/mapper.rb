# frozen_string_literal: true

require 'forwardable'
require 'mkit/container/docker/mapper'
require 'mkit/container/podman/image_name'

module MKIt
  module Container
    module Podman
      # Podman answers the Docker API; what differs from Docker is written here, the rest is Docker's.
      module Mapper
        extend SingleForwardable

        def_delegators Docker::Mapper, :network, :system_info, :disk_usage

        DEFAULT_NETWORK = 'podman' # inside the container; the list of networks (and a service) call it `bridge`

        # the address of a container in the default network is under `podman`, and the service asks for `bridge`
        def self.info(inspect)
          settings = inspect['NetworkSettings'] || {}
          networks = settings['Networks'] || {}
          return Docker::Mapper.info(inspect) unless networks.key?(DEFAULT_NETWORK)

          renamed = networks.transform_keys { |name| name == DEFAULT_NETWORK ? 'bridge' : name }
          Docker::Mapper.info(inspect.merge('NetworkSettings' => settings.merge('Networks' => renamed)))
        end

        # A removed container is `remove` in Podman (and has `init` and `cleanup` events); for Docker it is `destroy`.
        def self.event(payload)
          event = Docker::Mapper.event(payload)
          return event unless event.action == :remove

          Event.new(kind: event.kind, action: :destroy, container_id: event.container_id,
                    container_name: event.container_name, exit_code: event.exit_code)
        end

        # Podman keeps the images with the registry in the name
        def self.image(payload)
          tags = Array(payload['RepoTags']).map { |tag| ImageName.plain(tag) }
          Docker::Mapper.image(payload.merge('RepoTags' => tags))
        end

        def self.container_summary(payload)
          Docker::Mapper.container_summary(payload.merge('Image' => ImageName.plain(payload['Image'])))
        end

        # the usage report, the only one with the sizes, has neither the driver nor the mountpoint of the volumes
        def self.volume_info(payload)
          driver = payload['Driver'].to_s
          mountpoint = payload['Mountpoint'].to_s
          Docker::Mapper.volume_info(payload.merge('Driver' => driver.empty? ? 'local' : driver,
                                                   'Mountpoint' => mountpoint.empty? ? nil : mountpoint))
        end
      end
    end
  end
end
