# frozen_string_literal: true

require 'mkit/container/abstract'
require 'mkit/container/models'

module MKIt
  module Container
    # Contract for named volumes.
    class Volumes
      extend Abstract

      # find(name): Hash, nil when it does not exist
      # list: [Container::VolumeInfo], with size and ref_count when the runtime reports them
      abstract_methods :create, :find, :list, :remove
    end
  end
end
