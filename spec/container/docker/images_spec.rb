# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/docker/images'

describe MKIt::Container::Docker::Images do
  let(:client) { mock('client') }
  let(:images) { described_class.new(client) }

  it 'removes an image by id or by tag' do
    client.expects(:delete).with('/images/sha256:abc')
    client.expects(:delete).with('/images/nginx:1.25')
    images.remove('sha256:abc')
    images.remove('nginx:1.25')
  end

  it 'answers nil for an image that does not exist (the client answers nil for a 404)' do
    client.stubs(:delete).returns(nil)

    assert_nil images.remove('nope')
  end
end
