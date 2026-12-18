# frozen_string_literal: true

require 'faye/websocket'
require 'mkit/app/web_socket_peer'

# thin only gives the websocket the connection it needs with this adapter
Faye::WebSocket.load_adapter('thin')

module MKIt
  # What a route that answers with a websocket needs (faye-websocket, on thin).
  module WebSocketHelper
    PING_SECONDS = 30

    def websocket?
      Faye::WebSocket.websocket?(request.env)
    end

    # Answers the request with a websocket. The block gets the end of it (a WebSocketPeer) once it is open and makes the
    # listener (register / unregister) that serves it; the listener is unregistered when the websocket closes.
    def serve_websocket
      ws = Faye::WebSocket.new(request.env, nil, ping: PING_SECONDS)
      listener = nil
      ws.on(:open) { |_event| listener = open_websocket(ws) { |peer| yield peer } }
      ws.on(:close) { |_event| close_websocket(ws, listener) }
      ws.rack_response
    end

    private

    def open_websocket(ws, &make_listener)
      settings.sockets << ws
      listener = make_listener.call(WebSocketPeer.new(ws))
      settings.listeners << listener
      listener.register
      listener
    rescue StandardError => e
      MKItLogger.error("websocket could not be served: #{e.message}")
      ws.close(1011, 'internal error')
      nil
    end

    def close_websocket(ws, listener)
      MKItLogger.info("websocket closed [#{listener}]")
      settings.sockets.delete(ws)
      return unless listener

      settings.listeners.delete(listener)
      listener.unregister
    end
  end
end
