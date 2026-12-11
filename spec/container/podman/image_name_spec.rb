# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/podman/image_name'

describe MKIt::Container::Podman::ImageName do
  describe '.plain' do
    it 'is the way the images are written in a service, without the docker.io Podman adds' do
      assert_equal 'alpine:3.20', described_class.plain('docker.io/library/alpine:3.20')
      assert_equal 'myorg/app:1', described_class.plain('docker.io/myorg/app:1')
    end

    it 'keeps the other registries, and the images that are only local' do
      assert_equal 'quay.io/x/y:1', described_class.plain('quay.io/x/y:1')
      assert_equal 'localhost:5000/z:4', described_class.plain('localhost:5000/z:4')
      assert_equal 'localhost/app:1', described_class.plain('localhost/app:1')
    end

    it 'keeps what is not a name' do
      assert_nil described_class.plain(nil)
    end
  end
end
