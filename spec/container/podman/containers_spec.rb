# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/podman/containers'

describe MKIt::Container::Podman::Containers do
  let(:client) { mock('client') }
  let(:containers) { described_class.new(client) }

  it 'creates and pulls the image qualified with docker.io, as Docker does for a name without registry' do
    spec = stub(name: 'p1', image: 'myorg/app:1')
    MKIt::Container::Docker::Payload.expects(:new).with(spec, image: 'docker.io/myorg/app:1').twice
                                    .returns(stub(to_h: { 'Image' => 'docker.io/myorg/app:1' }))
    client.expects(:post).with('/containers/create', { 'Image' => 'docker.io/myorg/app:1' }, { name: 'p1' })
          .twice.returns(nil).then.returns('Id' => 'abc')
    client.expects(:post_raw).with('/images/create', nil, { fromImage: 'docker.io/myorg/app', tag: '1' },
                                   read_timeout: 600).returns('')
    client.expects(:post).with('/containers/abc/start')

    assert_equal 'abc', containers.run(spec)
  end

  describe '#log_path' do
    it 'is nil for the log drivers that have no file (journald answers an empty path)' do
      client.stubs(:get).with('/containers/c/json').returns('LogPath' => '')

      assert_nil containers.log_path('c')
    end
  end
end
