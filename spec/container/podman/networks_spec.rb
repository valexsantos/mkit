# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'mkit/container/podman/networks'

# aardvark-dns, the DNS of the networks of Podman, never hands a name with a single label (the name of a service) to
# the server a container was given with --dns; and it answers by itself for its search domain. The networks MKIt
# makes have no DNS of their own: the container asks the DNS of MKIt directly.
describe MKIt::Container::Podman::Networks do
  let(:client) { mock('client') }
  let(:networks) { described_class.new(client) }
  let(:create_path) { '/v4.0.0/libpod/networks/create' }
  let(:conflict) { MKIt::Container::Error.new('network name already used', status: 409) }

  it 'creates the network without the DNS of Podman' do
    client.expects(:post).with(create_path, 'name' => 'mkit', 'dns_enabled' => false).returns('name' => 'mkit')
    client.stubs(:get).with('/networks/mkit').returns('Id' => '1')

    assert_equal '1', networks.create('mkit')['Id'] # what the contract says: the network, as the other runtimes
  end

  it 'is a Docker network in everything else' do
    client.expects(:post).with('/networks/n1/connect', 'Container' => 'c')
    client.expects(:delete).with('/networks/n1')

    networks.attach('n1', 'c')
    networks.remove('n1')
  end

  describe '#create when the network already exists' do
    it 'is not an error: it answers the network that is there' do
      client.stubs(:post).with(create_path, anything).raises(conflict)
      client.stubs(:get).with('/networks/mkit').returns('Id' => '1')
      client.stubs(:get).with("#{create_path.sub('/create', '')}/mkit/json").returns('dns_enabled' => false)

      assert_equal '1', networks.create('mkit')['Id']
    end
  end

  # MKIt only creates a network that does not exist (it asks with find first): the network of an older MKIt is only seen
  # there, and a network cannot change it
  describe '#find a network that has the DNS of Podman' do
    let(:json_path) { '/v4.0.0/libpod/networks/mkit/json' }

    before { client.stubs(:get).with('/networks/mkit').returns('Id' => '1') }

    it 'says so: its containers do not resolve the name of a service' do
      client.stubs(:get).with(json_path).returns('dns_enabled' => true)
      MKItLogger.expects(:warn).with(regexp_matches(/network mkit has the DNS of Podman.*remove it/))

      assert_equal '1', networks.find('mkit')['Id']
    end

    it 'says it once for each network, not every time a pod is made' do
      client.stubs(:get).with(json_path).returns('dns_enabled' => true)
      MKItLogger.expects(:warn).once

      3.times { networks.find('mkit') }
    end

    it 'is quiet for a network without it' do
      client.stubs(:get).with(json_path).returns('dns_enabled' => false)
      MKItLogger.expects(:warn).never

      networks.find('mkit')
    end

    # the compatible API knows the network under another name (a service on `bridge` is on the network `podman`), libpod does not
    it 'does not fail, nor say anything, when libpod does not know the network by that name (it answers nothing)' do
      client.stubs(:get).with(json_path).returns(nil)
      MKItLogger.expects(:warn).never

      assert_equal '1', networks.find('mkit')['Id']
    end

    it 'does not fail when it cannot read the network to check it' do
      client.stubs(:get).with(json_path).raises(MKIt::Container::Error.new('gone', status: 404))

      assert_equal '1', networks.find('mkit')['Id']
    end
  end

  it 'answers nil for a network that is not there, without checking it' do
    client.stubs(:get).with('/networks/nope').returns(nil)
    client.expects(:get).with('/v4.0.0/libpod/networks/nope/json').never

    assert_nil networks.find('nope')
  end

  it 'still fails for any other error' do
    client.stubs(:post).raises(MKIt::Container::Error.new('boom', status: 500))

    assert_raises(MKIt::Container::Error) { networks.create('mkit') }
  end
end
