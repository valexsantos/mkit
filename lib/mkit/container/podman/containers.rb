# frozen_string_literal: true

require 'mkit/container/docker/containers'
require 'mkit/container/podman/mapper'

module MKIt
  module Container
    module Podman
      # Container operations through the Docker compatible API of Podman.
      class Containers < Docker::Containers
        LIBPOD = '/v4.0.0/libpod/containers'

        def initialize(client, mapper: Mapper, **options)
          super
        end

        # the compatible inspect does not have it, libpod says it (`State.CgroupPath`, `/machine.slice/libpod-<id>.scope`)
        def cgroup_path(id)
          @client.get("#{LIBPOD}/#{id}/json")&.dig('State', 'CgroupPath')
        end
      end
    end
  end
end
