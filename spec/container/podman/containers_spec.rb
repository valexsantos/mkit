# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/podman/containers'

describe MKIt::Container::Podman::Containers do
  let(:client) { mock('client') }
  let(:containers) { described_class.new(client) }

  # Podman finds a short name among its local images (also the ones that are only local, localhost/app:1) and pulls it
  # from docker.io: the name goes as the service wrote it
  it 'creates and pulls the image as the service writes it' do
    spec = stub(name: 'p1', image: 'myorg/app:1')
    MKIt::Container::Docker::Payload.expects(:new).with(spec).twice.returns(stub(to_h: { 'Image' => 'myorg/app:1' }))
    client.expects(:post).with('/containers/create', { 'Image' => 'myorg/app:1' }, { name: 'p1' })
          .twice.returns(nil).then.returns('Id' => 'abc')
    client.expects(:post_raw).with('/images/create', nil, { fromImage: 'myorg/app', tag: '1' }, read_timeout: 600).returns('')
    client.expects(:post).with('/containers/abc/start')

    assert_equal 'abc', containers.run(spec)
  end

  it 'maps with the rules of Podman, not those of Docker' do
    client.stubs(:get).with('/containers/c/json').returns(PodmanFixtures.inspect_of('in_default_network'))

    assert_match(/\A\d+\.\d+\.\d+\.\d+\z/, containers.find('c').ip_on('bridge'))
  end

  describe '#log_path' do
    it 'is nil for the log drivers that have no file (journald answers an empty path)' do
      client.stubs(:get).with('/containers/c/json').returns('LogPath' => '')

      assert_nil containers.log_path('c')
    end
  end
end
