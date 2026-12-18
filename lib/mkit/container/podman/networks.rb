# frozen_string_literal: true

require 'mkit/container/docker/networks'
require 'mkit/container/podman/mapper'

module MKIt
  module Container
    module Podman
      # Network operations through the Docker compatible API of Podman, except for the creation (the compatible
      # API cannot say what a network of Podman has that Docker's has not).
      #
      # The networks of Podman have a DNS of their own (aardvark-dns) that is the nameserver of their containers: the
      # server given with --dns (the one of MKIt) is only its upstream, and it never gets the names with a single
      # label (`web`, the name of a service). The networks made here have no DNS of Podman, so that a container
      # asks the server of MKIt itself, as it does with Docker.
      class Networks < Docker::Networks
        # the libpod API only knows the versions of Podman, not the ones of Docker
        LIBPOD = '/v4.0.0/libpod/networks'

        def initialize(client, mapper: Mapper)
          super
        end

        # a 409 is the network that is already there (the one that got there first wins): it is not changed
        def create(name)
          @client.post("#{LIBPOD}/create", 'name' => name, 'dns_enabled' => false)
          @client.get("/networks/#{name}") # made here: nothing to check
        rescue Container::Error => e
          raise unless e.status == 409

          find(name)
        end

        # MKIt only creates the networks that are not there: a network that an older MKIt made is met here
        def find(name)
          network = super
          warn_if_resolving_by_podman(name) unless network.nil?
          network
        end

        private

        # a network cannot change it: it has to be removed and made again. Once for each network.
        def warn_if_resolving_by_podman(name)
          return if warned.include?(name)

          warned << name
          # the compatible API knows `bridge` (the network `podman`) and libpod does not: nothing to check then
          return unless @client.get("#{LIBPOD}/#{name}/json")&.dig('dns_enabled')

          MKItLogger.warn("network #{name} has the DNS of Podman: its containers do not resolve the name of a " \
                          'service (only <service>.internal). Stop the services on it and remove it, mkit makes it again')
        rescue Container::Error
          nil # it only checks
        end

        def warned
          @warned ||= []
        end
      end
    end
  end
end
