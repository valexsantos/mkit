# frozen_string_literal: true

require 'mkit/container/containers'
require 'mkit/container/networks'
require 'mkit/container/volumes'
require 'mkit/container/events'
require 'mkit/container/images'
require 'mkit/container/system'

module MKIt
  module Container
    # Entry point of a container runtime: groups its resources.
    class Api
      attr_reader :containers, :networks, :volumes, :events, :images, :system

      def initialize(containers:, networks:, volumes:, events:, images:, system:)
        @containers = containers
        @networks = networks
        @volumes = volumes
        @events = events
        @images = images
        @system = system
      end
    end
  end
end
