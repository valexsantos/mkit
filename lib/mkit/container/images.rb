# frozen_string_literal: true

require 'mkit/container/abstract'
require 'mkit/container/models'

module MKIt
  module Container
    # Contract for the images of the runtime.
    class Images
      extend Abstract

      # list: [Container::Image], all the images the runtime has
      abstract_methods :list
    end
  end
end
