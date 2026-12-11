# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/podman/image_name'

describe MKIt::Container::Podman::ImageName do
  describe '.qualify' do
    {
      'alpine:3.20' => 'docker.io/library/alpine:3.20',
      'alpine' => 'docker.io/library/alpine',
      'myorg/app:1' => 'docker.io/myorg/app:1',
      'quay.io/x/y:1' => 'quay.io/x/y:1',
      'localhost/x:1' => 'localhost/x:1',
      'localhost:5000/x:1' => 'localhost:5000/x:1',
      'repo:5000/img' => 'repo:5000/img',
      'alpine@sha256:abc' => 'docker.io/library/alpine@sha256:abc',
      'docker.io/library/alpine:3.20' => 'docker.io/library/alpine:3.20'
    }.each do |given, expected|
      it "spells #{given} as #{expected}" do
        assert_equal expected, described_class.qualify(given)
      end
    end
  end

  describe '.plain' do
    it 'is the way the images are written in a service' do
      assert_equal 'alpine:3.20', described_class.plain('docker.io/library/alpine:3.20')
      assert_equal 'myorg/app:1', described_class.plain('docker.io/myorg/app:1')
      assert_equal 'quay.io/x/y:1', described_class.plain('quay.io/x/y:1')
    end

    it 'keeps what is not a name' do
      assert_nil described_class.plain(nil)
    end
  end
end
