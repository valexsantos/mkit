# frozen_string_literal: true

module MKIt
  module Container
    module Podman
      # How an image is written for Podman (in full) and how a service writes it (like Docker prints it).
      module ImageName
        REGISTRY = 'docker.io'
        LIBRARY = %r{\A#{Regexp.escape(REGISTRY)}/(library/)?}.freeze

        module_function

        # A name with no registry is a name of docker.io, as Docker takes it. Podman would look it up in the
        # registries of its own configuration, and refuses the short names that are not in its list.
        def qualify(image)
          return image if registry?(image)

          image.include?('/') ? "#{REGISTRY}/#{image}" : "#{REGISTRY}/library/#{image}"
        end

        def plain(image)
          image&.sub(LIBRARY, '')
        end

        # the first part of the name is a host when it has a dot or a port, or is localhost
        def registry?(image)
          host, slash, = image.partition('/')
          !slash.empty? && (host.match?(/[.:]/) || host == 'localhost')
        end
      end
    end
  end
end
