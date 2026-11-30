# frozen_string_literal: true

require 'support'

describe 'Container::Docker::Networks (real daemon)' do
  it 'creates, finds and removes a network' do
    name = unique(:networks)
    networks.create(name)

    assert networks.exists?(name)
    networks.remove(name)
    refute networks.exists?(name)
  end

  it 'returns nil for a network that does not exist' do
    assert_nil networks.find('mkit-it-nope')
  end

  it 'gives the container an ip on the network it runs in' do
    net = unique(:networks)
    networks.create(net)

    assert containers.find(start_container(network: net)).ip_on(net)
  end

  it 'attaches and detaches a running container' do
    net = unique(:networks)
    networks.create(net)
    id = start_container

    networks.attach(net, id)
    assert containers.find(id).ip_on(net)

    networks.detach(net, id)
    assert_nil containers.find(id).ip_on(net)
  end

  it 'refuses to remove a network that is in use' do
    net = unique(:networks)
    networks.create(net)
    start_container(network: net)

    assert_raises(MKIt::Container::Error) { networks.remove(net) }
  end
end
