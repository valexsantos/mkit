# frozen_string_literal: true

require 'mkit/container/abstract'
require 'mkit/container/models'

module MKIt
  module Container
    # Contract for what the runtime says about itself.
    class System
      extend Abstract

      # info: Container::SystemInfo (version, cpus, memory, storage driver, counts)
      # usage: Container::DiskUsage, what the runtime stores by kind of object. The runtime computes it when asked
      #        and can take seconds: cache it. It does not say how big or how free the disk is.
      abstract_methods :info, :usage
    end
  end
end
