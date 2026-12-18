# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'mkit/client/log_websocket_client'

# `mkit logs -f` in a pipe (`| grep`, a file) has to show each line as it comes, not when a buffer fills
describe MKIt::LogWebSocketClient do
  # an output that only gives what it holds when it is flushed, as a pipe does
  class BufferedOut
    attr_reader :flushed

    def initialize
      @held = +''
      @flushed = +''
    end

    def puts(text) = @held << "#{text}\n"

    def flush
      @flushed << @held
      @held = +''
    end
  end

  it 'flushes each line it shows' do
    out = BufferedOut.new
    client = described_class.new('ws://h:1/logs', {}, stdout: out)

    client.show('tick 1')
    assert_equal "tick 1\n", out.flushed
    client.show('tick 2')
    assert_equal "tick 1\ntick 2\n", out.flushed
  end
end
