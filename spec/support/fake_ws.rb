# frozen_string_literal: true

# Records what a listener sends through the websocket.
class FakeWs
  attr_reader :sent, :sent_binary, :handler, :binary_handler, :close_code

  def initialize
    @sent = []
    @sent_binary = []
    @closed = false
  end

  def send(data)
    @sent << data
  end

  def send_binary(data)
    @sent_binary << data
  end

  def onmessage(&block)
    @handler = block
  end

  def onbinary(&block)
    @binary_handler = block
  end

  def close_websocket(code = nil, _body = nil)
    @close_code = code
    @closed = true
  end

  def closed?
    @closed
  end
end
