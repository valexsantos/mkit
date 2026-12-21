# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.string :pods_network
  end
end

describe Service do
  let(:service) { described_class.new(name: 'web') }

  def pod(name, ready: false, ip: nil)
    stub(name: name, ip: ip, ready?: ready)
  end

  describe '#proxy_pods and #routable?' do
    it 'only routes to ready pods' do
      service.stubs(:pod).returns([pod('a', ready: true, ip: '10.0.0.5'), pod('b', ip: '10.0.0.6'), pod('c', ready: true, ip: '10.0.0.7')])
      assert_equal %w[a c], service.proxy_pods.map(&:name)
      assert service.routable?
    end

    it 'does not route to a ready pod that lost its ip' do
      service.stubs(:pod).returns([pod('a', ready: true)])
      refute service.routable?
    end

    it 'is not routable without pods' do
      service.stubs(:pod).returns([])
      refute service.routable?
    end

    it 'is not routable when no pod is ready (e.g. stopped, no ip, no container)' do
      service.stubs(:pod).returns([pod('a'), pod('b')])
      refute service.routable?
    end
  end

  describe '#proxy_filename' do
    it 'is built from the last octet of the lease ip and the name' do
      service.stubs(:lease).returns(stub(ip: '10.210.198.12'))
      assert_equal '0012_web.cfg', service.proxy_filename
    end
  end

  describe 'proxy config' do
    let(:frontend) do
      stub(name: 'in', port: '80', 'ssl?': false, mode: 'http', options: [], bind_options: [],
                     default_backend: 'app')
    end
    let(:backend) do
      stub(name: 'app', mode: 'http', load_balance: 'roundrobin', options: [], port: '8080',
                     bind_options: ['check'])
    end

    before do
      service.stubs(:lease).returns(stub(ip: '10.210.198.12'))
      service.stubs(:ingress).returns(stub(frontends: [frontend], backends: [backend]))
    end

    it 'has a server line for each ready pod, none for the others' do
      service.stubs(:pod).returns([pod('a', ready: true, ip: '10.0.0.5'), pod('b', ip: '10.0.0.7'), pod('c', ready: true, ip: '10.0.0.6')])
      config = service.proxy_config[:data]
      assert_match(/server a\s+10\.0\.0\.5:8080 check/, config)
      assert_match(/server c\s+10\.0\.0\.6:8080 check/, config)
      refute_match(/server b/, config)
    end

    it 'takes the defaults of its mode: a frontend and a backend of http are of mkit-http, of tcp are of mkit-tcp' do
      service.stubs(:pod).returns([pod('a', ready: true, ip: '10.0.0.5')])
      config = service.proxy_config[:data]
      assert_match(/^frontend\s+web-in-front from mkit-http$/, config)
      assert_match(/^backend web-app-back from mkit-http$/, config)

      tcp_front = stub(name: 'db', port: '5432', 'ssl?': false, mode: 'tcp', options: [], bind_options: [], default_backend: 'pg')
      tcp_back = stub(name: 'pg', mode: 'tcp', load_balance: 'roundrobin', options: [], port: '5432', bind_options: [])
      service.stubs(:ingress).returns(stub(frontends: [tcp_front], backends: [tcp_back]))
      config = service.proxy_config[:data]
      assert_match(/^frontend\s+web-db-front from mkit-tcp$/, config)
      assert_match(/^backend web-pg-back from mkit-tcp$/, config)
    end

    it 'never has a server line without an address' do
      service.stubs(:pod).returns([pod('a', ready: true)])
      refute_match(/^\s*server /, service.proxy_config[:data])
    end

    it 'is written to the file of the service' do
      service.stubs(:pod).returns([pod('a', ready: true, ip: '10.0.0.5')])
      assert_equal '0012_web.cfg', service.proxy_config[:filename]
    end
  end
end
