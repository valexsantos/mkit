# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/docker/networks'

describe MKIt::Container::Docker::Networks do
  let(:client) { mock('client') }
  let(:networks) { described_class.new(client) }

  it 'creates, attaches, detaches and removes' do
    client.expects(:post).with('/networks/create', 'Name' => 'mkit')
    client.expects(:post).with('/networks/n1/connect', 'Container' => 'c')
    client.expects(:post).with('/networks/n1/disconnect', 'Container' => 'c')
    client.expects(:delete).with('/networks/n1')
    networks.create('mkit')
    networks.attach('n1', 'c')
    networks.detach('n1', 'c')
    networks.remove('n1')
  end

  describe '#create when the network already exists' do
    # the runtime answers 409: two services that share a network may start together, both pass the exists? check
    let(:conflict) { MKIt::Container::Error.new('network with name mkit already exists', status: 409) }

    it 'is not an error: it answers the network that is there' do
      client.stubs(:post).with('/networks/create', 'Name' => 'mkit').raises(conflict)
      client.stubs(:get).with('/networks/mkit').returns('Id' => '1')

      assert_equal '1', networks.create('mkit')['Id']
    end

    it 'still fails for any other error' do
      client.stubs(:post).raises(MKIt::Container::Error.new('boom', status: 500))

      assert_raises(MKIt::Container::Error) { networks.create('mkit') }
    end
  end

  describe 'what the runtime lists' do
    # the daemon answers the containers of a network only when asked for that one, and none in the list
    let(:listed) do
      { 'Id' => 'abc', 'Name' => 'mkit', 'Driver' => 'bridge', 'Scope' => 'local', 'Internal' => false,
        'Created' => '2026-11-29T09:31:00.123456789Z', 'Containers' => nil,
        'IPAM' => { 'Config' => [{ 'Subnet' => '172.19.0.0/16', 'Gateway' => '172.19.0.1' }] } }
    end
    let(:inspected) do
      listed.merge('Containers' => { 'c1' => { 'Name' => 'web-1', 'IPv4Address' => '172.19.0.2/16' },
                                     'c2' => { 'Name' => 'ext', 'IPv4Address' => '' } })
    end

    it 'lists the networks, without their containers' do
      client.stubs(:get).with('/networks').returns([listed])
      network = networks.list.first

      assert_equal %w[abc mkit bridge local], [network.id, network.name, network.driver, network.scope]
      assert_equal false, network.internal
      assert_equal [{ 'subnet' => '172.19.0.0/16', 'gateway' => '172.19.0.1' }], network.subnets
      assert_kind_of Time, network.created_at
      assert_nil network.containers
    end

    it 'gives one network with the containers that are attached, and their address' do
      client.stubs(:get).with('/networks/mkit').returns(inspected)

      assert_equal [{ 'name' => 'web-1', 'ip' => '172.19.0.2' }, { 'name' => 'ext', 'ip' => nil }],
                   networks.detail('mkit').containers.sort_by { |c| c['name'] }.reverse
    end

    it 'says an empty network has no containers (not that it is not known)' do
      client.stubs(:get).with('/networks/mkit').returns(listed.merge('Containers' => {}))

      assert_equal [], networks.detail('mkit').containers
    end

    it 'gives nil for a network that is not there' do
      client.stubs(:get).with('/networks/nope').returns(nil)

      assert_nil networks.detail('nope')
    end

    it 'takes a network without address configuration (host, none)' do
      client.stubs(:get).with('/networks').returns([listed.merge('IPAM' => { 'Config' => nil })])

      assert_equal [], networks.list.first.subnets
    end
  end

  it 'finds networks and tells if they exist' do
    client.stubs(:get).with('/networks/mkit').returns('Id' => '1')
    client.stubs(:get).with('/networks/none').returns(nil)
    assert_equal '1', networks.find('mkit')['Id']
    assert networks.exists?('mkit')
    refute networks.exists?('none')
  end
end
