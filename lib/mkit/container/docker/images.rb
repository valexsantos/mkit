# frozen_string_literal: true

require 'mkit/container/images'
require 'mkit/container/docker/mapper'

module MKIt
  module Container
    module Docker
      # Image listing through the Docker Engine API.
      class Images < Container::Images
        def initialize(client, mapper: Mapper)
          super()
          @client = client
          @mapper = mapper
        end

        def find(ref)
          @client.get("/images/#{ref}/json")
        end

        def list
          Array(@client.get('/images/json')).map { |payload| @mapper.image(payload) }
        end

        def remove(ref)
          @client.delete("/images/#{ref}")
        end
      end
    end
  end
end
