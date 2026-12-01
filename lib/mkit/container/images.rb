# frozen_string_literal: true

require 'mkit/container/abstract'
require 'mkit/container/models'

module MKIt
  module Container
    # Contract for the images of the runtime.
    class Images
      extend Abstract

      # list: [Container::Image], all the images the runtime has
      # remove(ref): drops an image by id or by "repo:tag" (a tag only untags it while the image has other tags); nil
      #              when it does not exist, raises Container::Error (status 409) while a container uses it
      abstract_methods :list, :remove
    end
  end
end
