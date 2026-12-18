# frozen_string_literal: true

require 'eventmachine'

module MKIt
  # The end of a websocket (faye-websocket) that the listeners of the server write to and read from: send, send_binary,
  # onmessage (text), onbinary and close_websocket. The listeners run their own threads (they read a container stream),
  # and the websocket belongs to the EventMachine thread: what is written goes through it.
  class WebSocketPeer
    # later: how a block gets to run in the thread of the websocket
    def initialize(ws, later: ->(&block) { EM.next_tick(&block) })
      @ws = ws
      @later = later
    end

    def send(text)
      @later.call { @ws.send(text) }
    end

    def send_binary(bytes)
      @later.call { @ws.send(bytes.bytes) }
    end

    # a text message
    def onmessage
      @ws.on(:message) { |event| yield event.data if event.data.is_a?(String) }
    end

    # a binary message, as a string of bytes
    def onbinary
      @ws.on(:message) { |event| yield event.data.pack('C*') if event.data.is_a?(Array) }
    end

    # code: one of the application (4000..4999), or none for a normal close
    def close_websocket(code = nil, reason = nil)
      @later.call { @ws.close(code, reason) }
    end
  end
end
