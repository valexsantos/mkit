# frozen_string_literal: true

require 'spec_helper'
require 'erb'
require 'mkit/client/websocket_client'

# what `mkit exec` returns is how the command ended, and mkit ends the same way
describe MKIt::WebSocketClient do
  let(:client) { described_class.new('http://localhost:4567', 'key') }
  let(:console) { stub(error: nil) }

  def exec_with(verb: :ws_console)
    MKIt::ConsoleWebSocketClient.stubs(:new).returns(console)
    client.request({ verb: verb, uri: '/services/web/pods/exec' }, {})
  end

  it 'has nothing to print when the command ended well, or the server did not say how it ended' do
    [0, nil].each do |code|
      console.stubs(:doIt).returns(code)
      assert_nil exec_with
    end
  end

  it 'ends with the exit code of the command, when it is not 0' do
    console.stubs(:doIt).returns(3)

    error = assert_raises(MKIt::CommandExited) { exec_with }
    assert_equal 3, error.status
  end

  it 'says a connection that failed, as always, before the exit code' do
    console.stubs(:doIt).returns(1)
    console.stubs(:error).returns('Errno::ECONNREFUSED')

    assert_raises(MKIt::ConnectionFailed) { exec_with }
  end
end
