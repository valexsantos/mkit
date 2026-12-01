# frozen_string_literal: true

require 'mkit/container/images'
require 'mkit/container/docker/mapper'

module MKIt
  module Container
    module Docker
      # Image listing through the Docker Engine API.
      class Images < Container::Images
        def initialize(client)
          super()
          @client = client
        end

        def list
          Array(@client.get('/images/json')).map { |payload| Mapper.image(payload) }
        end

        def remove(ref)
          @client.delete("/images/#{ref}")
        end
      end
    end
  end
end
