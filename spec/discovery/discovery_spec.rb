# frozen_string_literal: true

require 'spec_helper'
require 'mkit/discovery/volume_resolvers'

describe MKIt::Discovery do
  let(:registry) { MKIt::Discovery.registry }

  it 'parses a volume' do
    ref = registry.parse('volume://data:/var/lib/data')
    assert_equal %w[volume data /var/lib/data], ref.to_a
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
    assert_equal 'volume', registry.resolver_for('volume://a:/b').scheme
    assert_equal 'volume', registry.for_ctype(MKIt::CType::DOCKER_STORAGE).scheme
    assert_equal 'local', registry.for_ctype(MKIt::CType::LOCAL_STORAGE).scheme
  end

  it 'still takes docker:// for the same volume, and says it as volume://' do
    assert_same registry.for_scheme('volume'), registry.for_scheme('docker')
    assert_equal 'volume://a:/b', registry.resolver_for('docker://a:/b').uri(registry.parse('docker://a:/b'))
  end

  it 'keeps the public format of a volume' do
    resolver = registry.for_scheme('volume')
    assert_equal 'volume://a:/b', resolver.uri(registry.parse('volume://a:/b'))
    assert_equal '/h:/b', registry.for_scheme('local').uri(registry.parse('/h:/b'))
  end

  it 'creates and removes the docker volume through the runtime' do
    volumes = mock('volumes')
    volumes.expects(:create).with('a')
    volumes.expects(:remove).with('a')
    resolver = MKIt::Discovery::DockerVolumeResolver.new(volumes: volumes)
    ref = registry.parse('volume://a:/b')
    resolver.deploy(ref)
    resolver.remove(ref)
  end
end
