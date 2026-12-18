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

  describe 'the address' do
    def uri_of(request, data)
      seen = nil
      klass = request[:verb] == :ws ? MKIt::LogWebSocketClient : MKIt::ConsoleWebSocketClient
      klass.stubs(:new).with { |uri, _| seen = uri }.returns(stub(error: nil, doIt: nil))
      client.request(request, data)
      seen
    end

    it 'has the parameters encoded: a command can have a space, a >, a ; or a ç' do
      command = %(["sh", "-c", "echo ção >&2; ls | wc"])
      uri = uri_of({ verb: :ws_console, uri: '/services/web/pods/exec', params: [:varargs] }, { id: 'web', varargs: command })

      assert_equal "ws://localhost:4567/services/web/pods/exec?varargs=#{URI.encode_www_form_component(command)}", uri
      assert_predicate uri, :ascii_only?
      assert_equal command, URI.decode_www_form(URI(uri).query).to_h['varargs']
    end

    it 'leaves the templates of a flag for the ERB of the address (-f is follow=<%=true%>), and encodes the rest' do
      uri = uri_of({ verb: :ws, uri: '/services/<%=id%>/logs', params: %i[follow nr_lines] },
                   { id: 'web', follow: '<%=true%>', nr_lines: '5 0' })

      assert_equal 'ws://localhost:4567/services/web/logs?follow=true&nr_lines=5+0', uri
    end
  end

  describe 'a connection the server refuses' do
    # the websocket library only says the status of the handshake: the server says why when it is asked without the upgrade
    let(:refused) { 'Error during WebSocket handshake: Unexpected response code: 404' }
    let(:answers) { {} }
    let(:fetch) { ->(uri, _headers) { answers[:asked] = uri; answers[:response] } }
    let(:client) { described_class.new('https://192.168.65.4:4567', 'key', fetch: fetch) }

    def refuse(response)
      answers[:response] = response
      console.stubs(:doIt).returns(nil)
      console.stubs(:error).returns(refused)
      MKIt::ConsoleWebSocketClient.stubs(:new).returns(console)
      client.request({ verb: :ws_console, uri: '/services/web/pods/exec', params: [:varargs] }, { varargs: '["sh"]' })
    end

    it 'says what the server says (the service is not there), as the other commands do' do
      error = assert_raises(MKIt::RequestFailed) { refuse(stub(code: '404', message: 'Not Found', body: "Couldn't find Service 'web'")) }

      assert_equal "Couldn't find Service 'web'", error.message
      assert_equal 'https://192.168.65.4:4567/services/web/pods/exec?varargs=%5B%22sh%22%5D', answers[:asked]
    end

    it 'says the status when the server says nothing readable' do
      error = assert_raises(MKIt::RequestFailed) { refuse(stub(code: '404', message: 'Not Found', body: '')) }

      assert_equal '404 Not Found', error.message
    end

    it 'says the status when the server cannot be asked again' do
      answers[:response] = nil
      console.stubs(:doIt).returns(nil)
      console.stubs(:error).returns(refused)
      MKIt::ConsoleWebSocketClient.stubs(:new).returns(console)
      error = assert_raises(MKIt::RequestFailed) { client.request({ verb: :ws_console, uri: '/x' }, {}) }

      assert_equal 'the server refused the connection (404)', error.message
    end
  end
end
