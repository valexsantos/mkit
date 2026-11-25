# frozen_string_literal: true

require 'spec_helper'
require 'mkit/discovery/volume_resolvers'

describe MKIt::Discovery do
  let(:registry) { MKIt::Discovery.registry }

  it 'parses a docker volume' do
    ref = registry.parse('docker://data:/var/lib/data')
    assert_equal %w[docker data /var/lib/data], ref.to_a
  end

  it 'parses a bare absolute path as local' do
    ref = registry.parse('/srv/data:/data')
    assert_equal %w[local /srv/data /data], ref.to_a
  end

  it 'rejects a reference without scheme' do
    assert_raises(MKIt::Discovery::UnknownScheme) { registry.parse('data:/x') }
  end

  it 'rejects a scheme nobody resolves' do
    assert_raises(MKIt::Discovery::UnknownScheme) { registry.resolver_for('vault://a/b:/c') }
  end

  it 'finds the resolver by scheme and by ctype' do
    assert_equal 'docker', registry.resolver_for('docker://a:/b').scheme
    assert_equal 'local', registry.for_ctype(MKIt::CType::LOCAL_STORAGE).scheme
  end

  it 'keeps the public format of a docker volume' do
    resolver = registry.for_scheme('docker')
    assert_equal 'docker://a:/b', resolver.uri(registry.parse('docker://a:/b'))
    assert_equal '/h:/b', registry.for_scheme('local').uri(registry.parse('/h:/b'))
  end

  it 'creates and removes the docker volume through the runtime' do
    volumes = mock('volumes')
    volumes.expects(:create).with('a')
    volumes.expects(:remove).with('a')
    resolver = MKIt::Discovery::DockerVolumeResolver.new(volumes: volumes)
    ref = registry.parse('docker://a:/b')
    resolver.deploy(ref)
    resolver.remove(ref)
  end
end
