# frozen_string_literal: true

require 'forwardable'
require 'mkit/container/docker/mapper'

module MKIt
  module Container
    module Podman
      # Podman answers the Docker API; what differs from Docker is written here, the rest is Docker's.
      module Mapper
        extend SingleForwardable

        def_delegators Docker::Mapper, :info, :container_summary, :network, :image, :volume_info, :system_info,
                       :disk_usage, :event
      end
    end
  end
end
