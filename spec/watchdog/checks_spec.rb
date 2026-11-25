# frozen_string_literal: true

require 'spec_helper'
require 'socket'
require 'mkit/container/errors'
require 'mkit/watchdog/http_check'
require 'mkit/watchdog/cmd_check'

describe 'probe checks' do
  let(:pod) { OpenStruct.new(name: 'web', ip: '10.0.0.5') }

  describe MKIt::Watchdog::HttpCheck do
    let(:probe) { OpenStruct.new(port: 8080, path: '/health', timeout: 1) }

    def check(code: nil, error: nil)
      fetcher = lambda do |host, port, path, timeout|
        @request = [host, port, path, timeout]
        raise error if error

        code
      end
      described_class.new(fetcher: fetcher).call(pod, probe)
    end

    it 'asks the pod address, port and path' do
      check(code: 200)
      assert_equal ['10.0.0.5', 8080, '/health', 1], @request
    end

    [200, 204, 301, 399].each do |code|
      it("passes on #{code}") { assert check(code: code).ok? }
    end

    [400, 404, 500, 503].each do |code|
      it("fails on #{code}") do
        result = check(code: code)
        refute result.ok?
        assert_match(/#{code}/, result.message)
      end
    end

    it 'fails when the connection fails' do
      result = check(error: Errno::ECONNREFUSED.new)
      refute result.ok?
      assert_match(/refused/i, result.message)
    end

    it 'fails on timeout' do
      refute check(error: Net::ReadTimeout.new).ok?
    end

    it 'fails without an ip, without asking' do
      pod.ip = nil
      result = described_class.new(fetcher: ->(*) { flunk }).call(pod, probe)
      refute result.ok?
    end

    describe 'default fetcher' do
      def serve(status)
        server = TCPServer.new('127.0.0.1', 0)
        Thread.new do
          client = server.accept
          client.gets
          client.print "HTTP/1.1 #{status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
          client.close
        end
        server
      end

      it 'talks http' do
        server = serve('200 OK')
        pod.ip = '127.0.0.1'
        assert described_class.new.call(pod, OpenStruct.new(port: server.addr[1], path: '/', timeout: 1)).ok?
      ensure
        server&.close
      end

      it 'fails on a server error' do
        server = serve('503 Service Unavailable')
        pod.ip = '127.0.0.1'
        refute described_class.new.call(pod, OpenStruct.new(port: server.addr[1], path: '/', timeout: 1)).ok?
      ensure
        server&.close
      end

      it 'fails when nobody listens' do
        server = TCPServer.new('127.0.0.1', 0)
        port = server.addr[1]
        server.close
        pod.ip = '127.0.0.1'
        refute described_class.new.call(pod, OpenStruct.new(port: port, path: '/', timeout: 1)).ok?
      end
    end
  end

  describe MKIt::Watchdog::CmdCheck do
    let(:containers) { mock('containers') }
    let(:probe) { OpenStruct.new(command: 'pg_isready -q', timeout: 1) }
    let(:check) { described_class.new(containers: containers) }

    it 'passes when the command succeeds in the container' do
      containers.expects(:exec).with('web', 'pg_isready -q').returns('ok')
      assert check.call(pod, probe).ok?
    end

    it 'fails when the command exits with an error' do
      containers.stubs(:exec).raises(MKIt::Container::ExecFailed, "exec 'pg_isready' exited with 2")
      result = check.call(pod, probe)
      refute result.ok?
      assert_match(/exited with 2/, result.message)
    end

    it 'fails when the container cannot be reached' do
      containers.stubs(:exec).raises(MKIt::Container::NotFound, 'gone')
      refute check.call(pod, probe).ok?
    end

    it 'fails when the command takes longer than the timeout' do
      containers.stubs(:exec).with { sleep 2 }
      result = check.call(pod, OpenStruct.new(command: 'slow', timeout: 0.1))
      refute result.ok?
      assert_match(/timed out/i, result.message)
    end
  end
end
