# frozen_string_literal: true

require 'mkit/container/system'
require 'mkit/container/docker/mapper'

module MKIt
  module Container
    module Docker
      # What the Docker daemon says about itself.
      class System < Container::System
        def initialize(client)
          super()
          @client = client
        end

        def info
          Mapper.system_info(@client.get('/info'), @client.get('/version'))
        end

        # the daemon works the sizes out when asked: this can take seconds with many volumes
        def usage
          Mapper.disk_usage(@client.get('/system/df'))
        end
      end
    end
  end
end
