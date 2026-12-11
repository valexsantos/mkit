# frozen_string_literal: true

require 'mkit/container/volumes'
require 'mkit/container/docker/mapper'

module MKIt
  module Container
    module Docker
      # Volume operations through the Docker Engine API.
      class Volumes < Container::Volumes
        def initialize(client, mapper: Mapper)
          super()
          @client = client
          @mapper = mapper
        end

        def create(name)
          @client.post('/volumes/create', 'Name' => name)
        end

        def find(name)
          @client.get("/volumes/#{name}")
        end

        # with the sizes and the number of containers that use each one: only the usage report has them
        def list
          report = @client.get('/system/df', type: 'volume')
          Array(report && report['Volumes']).map { |payload| @mapper.volume_info(payload) }
        end

        def remove(name)
          @client.delete("/volumes/#{name}")
        end
      end
    end
  end
end
