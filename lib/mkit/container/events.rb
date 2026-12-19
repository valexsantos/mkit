# frozen_string_literal: true

require 'mkit/container/abstract'

module MKIt
  module Container
    # Contract for the runtime event stream.
    class Events
      extend Abstract

      # each(since: nil) { |event| }: blocks yielding Container::Event until the stream closes.
      # since (a Time): the runtime replays the events from that moment on, so none is lost between knowing the
      # state and the subscription being up.
      abstract_methods :each
    end
  end
end
