# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/spec'
require 'mkit/container/docker/payload'

describe MKIt::Container::Docker::Payload do
  def payload(resource: nil, command: 'sh -c "echo hi"')
    svc = stub(
      image: 'nginx:1', command: command, pods_network: 'mkit', my_dns: '10.0.0.1', resource: resource,
      service_config: [stub(ctype: MKIt::CType::ENVIRONMENT.to_s, key: 'A', value: 'b c')],
      volume: [stub(name: 'v', path: '/data', read_only: false)]
    )
    described_class.new(MKIt::Container::Spec.new(name: 'p1', service: svc)).to_h
  end

  it 'builds the container payload' do
    h = payload
    assert_equal 'nginx:1', h['Image']
    assert_equal ['A=b c'], h['Env']
    assert_equal ['sh', '-c', 'echo hi'], h['Cmd']
    assert_equal ['v:/data'], h['HostConfig']['Binds']
    assert_equal 'mkit', h['HostConfig']['NetworkMode']
    assert_equal ['10.0.0.1'], h['HostConfig']['Dns']
  end

  it 'labels the container as one of mkit' do
    assert_equal({ 'mkit.managed' => 'true' }, payload['Labels'])
  end

  it 'leaves restarting to mkit' do
    assert_equal({ 'Name' => 'no' }, payload['HostConfig']['RestartPolicy'])
  end

  it 'sends no dns entry when the service has none' do
    svc = stub(image: 'i', command: nil, pods_network: 'n', my_dns: nil, service_config: [], volume: [], resource: nil)
    h = described_class.new(MKIt::Container::Spec.new(name: 'p', service: svc)).to_h
    assert_empty h['HostConfig']['Dns']
  end

  it 'omits Cmd when the service has no command' do
    refute payload(command: '').key?('Cmd')
  end

  it 'maps resource limits to NanoCpus and bytes' do
    hc = payload(resource: stub(cpu_limits: '500m', memory_limits: '512Mi',
                                cpu_requests: '250m', memory_requests: '256Mi'))['HostConfig']
    assert_equal 500_000_000, hc['NanoCpus']
    assert_equal 512 * 1024 * 1024, hc['Memory']
    assert_equal hc['Memory'], hc['MemorySwap'] # the memory is the total: no swap on top of it
    assert_equal 256, hc['CpuShares']
    assert_equal 256 * 1024 * 1024, hc['MemoryReservation']
  end

  it 'sends no limits when none are set' do
    hc = payload['HostConfig']
    %w[NanoCpus Memory MemorySwap CpuShares MemoryReservation].each { |k| refute hc.key?(k) }
  end
end
