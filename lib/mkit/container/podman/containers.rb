# frozen_string_literal: true

require 'mkit/container/docker/containers'
require 'mkit/container/podman/image_name'

module MKIt
  module Container
    module Podman
      # Container operations through the Docker compatible API of Podman.
      class Containers < Docker::Containers
        protected

        def image_ref(image)
          ImageName.qualify(image)
        end
      end
    end
  end
end
