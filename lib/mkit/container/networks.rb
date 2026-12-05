# frozen_string_literal: true

require 'mkit/container/abstract'

module MKIt
  module Container
    # Contract for container networks.
    class Networks
      extend Abstract

      # create(name): idempotent, a network that already exists is not an error (two services may create the same
      #               one at the same time): it answers the network
      # find(name): Hash, nil when it does not exist
      # list: [Container::NetworkInfo], without their containers
      # detail(name): Container::NetworkInfo with its containers, nil when it does not exist
      abstract_methods :create, :find, :list, :detail, :attach, :detach, :remove

      # the networks the runtime makes itself: it does not let them go
      PREDEFINED = %w[bridge host none].freeze

      def exists?(name)
        !find(name).nil?
      end
    end
  end
end
