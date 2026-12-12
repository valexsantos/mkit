# frozen_string_literal: true

module MKIt
  module Container
    module Podman
      # How an image is written for Podman (in full) and how a service writes it (like Docker prints it).
      module ImageName
        REGISTRY = 'docker.io'
        LIBRARY = %r{\A#{Regexp.escape(REGISTRY)}/(library/)?}.freeze

        module_function

        def plain(image)
          image&.sub(LIBRARY, '')
        end
      end
    end
  end
end
