# frozen_string_literal: true

require 'mkit/container/networks'
require 'mkit/container/errors'
require 'mkit/container/docker/mapper'

module MKIt
  module Container
    module Docker
      # Network operations through the Docker Engine API.
      class Networks < Container::Networks
        def initialize(client, mapper: Mapper)
          super()
          @client = client
          @mapper = mapper
        end

        # a 409 is the network that is already there (the one that got there first wins)
        def create(name)
          @client.post('/networks/create', 'Name' => name)
        rescue Container::Error => e
          raise unless e.status == 409

          find(name)
        end

        def find(name)
          @client.get("/networks/#{name}")
        end

        def list
          Array(@client.get('/networks')).map { |payload| @mapper.network(payload) }
        end

        def detail(name)
          payload = @client.get("/networks/#{name}")
          payload && @mapper.network(payload)
        end

        def attach(network, container)
          @client.post("/networks/#{network}/connect", 'Container' => container)
        end

        def detach(network, container)
          @client.post("/networks/#{network}/disconnect", 'Container' => container)
        end

        def remove(network)
          @client.delete("/networks/#{network}")
        end
      end
    end
  end
end
