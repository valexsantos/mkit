# frozen_string_literal: true

require 'spec_helper'
require 'socket'
require 'tmpdir'
require 'open3'
require 'rbconfig'
require 'mkit/client/connection_failed'
require 'mkit/client/http_client'
require 'mkit/client/websocket_client'

# the client must say that it cannot reach the server, not die with the trace of the HTTP library
describe MKIt::ConnectionFailed do
  # a port nobody listens on: the connection is really refused
  def closed_port
    server = TCPServer.new('127.0.0.1', 0)
    server.addr[1].tap { server.close }
  end

  describe '.wrap' do
    {
      Errno::ECONNREFUSED => 'connection refused',
      Errno::EHOSTUNREACH => 'host unreachable',
      Errno::ENETUNREACH => 'network unreachable',
      Errno::ETIMEDOUT => 'connection timed out',
      Net::OpenTimeout => 'connection timed out',
      SocketError => 'unknown host',
      Errno::ENOENT => 'socket not found'
    }.each do |error, reason|
      it "says why the connection failed: #{reason}" do
        failed = assert_raises(described_class) do
          described_class.wrap('https://minion:4567') { raise error }
        end

        assert_equal "cannot connect to mkit server at https://minion:4567 - is it running? (#{reason})", failed.message
      end
    end

    it 'gives back what the block returns' do
      assert_equal 7, described_class.wrap('http://x') { 7 }
    end

    it 'does not hide other errors' do
      assert_raises(ArgumentError) { described_class.wrap('http://x') { raise ArgumentError, 'bad' } }
    end
  end

  describe 'the HTTP client' do
    it 'raises it when nothing listens on the server address' do
      url = "http://127.0.0.1:#{closed_port}"
      client = MKIt::HttpClient.new(url, 'id')

      failed = assert_raises(described_class) { client.request({ verb: 'get', uri: '/api/v1/services' }, {}) }

      assert_equal "cannot connect to mkit server at #{url} - is it running? (connection refused)", failed.message
    end
  end

  # logs and console talk to the server through a websocket, whose error is the name of the exception
  describe 'the websocket client' do
    %w[ws ws_console].each do |verb|
      it "raises it when nothing listens on the server address (#{verb})" do
        url = "http://127.0.0.1:#{closed_port}"
        client = MKIt::WebSocketClient.new(url, 'id')

        failed = assert_raises(described_class) do
          capture_io { client.request({ verb: verb, uri: '/api/v1/x' }, {}) }
        end

        assert_equal "cannot connect to mkit server at #{url} - is it running? (connection refused)", failed.message
      end
    end

    it 'leaves the other errors as they were' do
      assert_nil described_class.from_name('http://x', 'Unexpected response code: 401')
    end
  end

  describe 'the mkit command' do
    it 'prints one line and exits with 1, no trace' do
      url = "http://127.0.0.1:#{closed_port}"
      Dir.mktmpdir('mkit-home') do |home|
        FileUtils.mkdir_p("#{home}/.mkit", mode: 0o700)
        File.write("#{home}/.mkit/mkitc_config.yml", { 'mkit' => { 'local' => { 'server.uri' => url } }, 'my_id' => 'abc' }.to_yaml)
        File.chmod(0o600, "#{home}/.mkit/mkitc_config.yml")
        File.write("#{home}/.mkit/current", 'local')
        root = File.expand_path('../..', __dir__)
        _out, err, status = Open3.capture3({ 'HOME' => home }, RbConfig.ruby, "-I#{root}/lib", "#{root}/bin/mkit", 'ps')

        assert_equal 1, status.exitstatus
        assert_equal "cannot connect to mkit server at #{url} - is it running? (connection refused)\n", err
      end
    end
  end
end
