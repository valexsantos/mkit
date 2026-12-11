# frozen_string_literal: true

require 'mkit/container/docker/containers'

module MKIt
  module Container
    module Podman
      # Container operations through the Docker compatible API of Podman.
      class Containers < Docker::Containers
      end
    end
  end
end
