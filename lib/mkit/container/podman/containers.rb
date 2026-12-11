# frozen_string_literal: true

require 'mkit/container/docker/containers'
require 'mkit/container/podman/mapper'

module MKIt
  module Container
    module Podman
      # Container operations through the Docker compatible API of Podman.
      class Containers < Docker::Containers
        def initialize(client, mapper: Mapper)
          super
        end
      end
    end
  end
end
