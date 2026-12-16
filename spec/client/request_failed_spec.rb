# frozen_string_literal: true

require 'spec_helper'
require 'socket'
require 'tmpdir'
require 'open3'
require 'rbconfig'
require 'yaml'
require 'fileutils'
require 'mkit/client/request_failed'
require 'mkit/client/http_client'

# the server said no (a 4xx or a 5xx): the client prints what it said, once, and exits with 1
describe MKIt::RequestFailed do
  def response(klass, code, message, body)
    klass.new('1.1', code, message).tap { |res| res.stubs(:body).returns(body) }
  end

  describe 'the HTTP client' do
    let(:client) { MKIt::HttpClient.new('http://x', 'id') }

    def request
      client.request({ verb: 'delete', uri: '/services/web/pods/nope' }, {})
    end

    it 'raises the text of the server on a 404' do
      client.stubs(:client).returns(response(Net::HTTPNotFound, '404', 'Not Found', "Couldn't find Pod 'nope'\n"))

      failed = assert_raises(described_class) { request }

      assert_equal "Couldn't find Pod 'nope'", failed.message
    end

    it 'raises the status when the server said nothing readable (a page, or nothing)' do
      client.stubs(:client).returns(response(Net::HTTPNotFound, '404', 'Not Found', '<h1>Not Found</h1>'))

      assert_equal '404 Not Found', assert_raises(described_class) { request }.message
    end

    it 'raises on a 500 too' do
      client.stubs(:client).returns(response(Net::HTTPInternalServerError, '500', 'Internal Server Error', ''))

      assert_equal '500 Internal Server Error', assert_raises(described_class) { request }.message
    end

    it 'gives back the body of a 202' do
      client.stubs(:client).returns(response(Net::HTTPAccepted, '202', 'Accepted', "ID  NAME\n"))

      assert_equal "ID  NAME\n", request
    end
  end

  describe 'the mkit command' do
    # answers every request with a 404 and a line of text
    def server
      TCPServer.new('127.0.0.1', 0).tap do |tcp|
        Thread.new do
          loop do
            socket = tcp.accept
            socket.gets("\r\n\r\n")
            body = "Couldn't find Pod 'nope'\n"
            socket.write("HTTP/1.1 404 Not Found\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
            socket.close
          end
        rescue IOError
          nil
        end
      end
    end

    it 'prints it to stderr and exits with 1' do
      tcp = server
      url = "http://127.0.0.1:#{tcp.addr[1]}"
      Dir.mktmpdir('mkit-home') do |home|
        FileUtils.mkdir_p("#{home}/.mkit", mode: 0o700)
        File.write("#{home}/.mkit/mkitc_config.yml", { 'mkit' => { 'local' => { 'server.uri' => url } }, 'my_id' => 'abc' }.to_yaml)
        File.chmod(0o600, "#{home}/.mkit/mkitc_config.yml")
        File.write("#{home}/.mkit/current", 'local')
        root = File.expand_path('../..', __dir__)
        out, err, status = Open3.capture3({ 'HOME' => home }, RbConfig.ruby, "-I#{root}/lib", "#{root}/bin/mkit",
                                          'rm-pod', 'web', 'nope')

        assert_equal 1, status.exitstatus
        assert_equal '', out
        assert_equal "Couldn't find Pod 'nope'\n", err
      end
    ensure
      tcp&.close
    end
  end
end
