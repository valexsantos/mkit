# frozen_string_literal: true

require 'mkit/container/system'
require 'mkit/container/docker/mapper'

module MKIt
  module Container
    module Docker
      # What the Docker daemon says about itself.
      class System < Container::System
        def initialize(client, mapper: Mapper)
          super()
          @client = client
          @mapper = mapper
        end

        def info
          @mapper.system_info(@client.get('/info'), @client.get('/version'))
        end

        # a runtime that does not answer in a few seconds is as good as down: the probe must not wait a minute
        PING_TIMEOUT = 3

        def ping
          @client.get_raw('/_ping', {}, read_timeout: PING_TIMEOUT)
          true
        end

        # the daemon works the sizes out when asked: this can take seconds with many volumes
        def usage
          @mapper.disk_usage(@client.get('/system/df'))
        end
      end
    end
  end
end
