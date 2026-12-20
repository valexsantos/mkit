# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/spec'
require 'mkit/pod_environment'

describe MKIt::Container::Spec do
  def service(**attrs)
    stub({ image: 'nginx:1', command: 'sh -c "echo hi"', pods_network: 'mkit', my_dns: '10.0.0.1',
                     service_config: [stub(ctype: MKIt::CType::ENVIRONMENT.to_s, key: 'A', value: 'b c'),
                                     stub(ctype: 'other', key: 'X', value: 'y')],
                     volume: [stub(name: 'v', path: '/data')], resource: nil }.merge(attrs))
  end

  let(:spec) { described_class.new(name: 'p1', service: service) }

  it 'exposes the runtime neutral description of the container' do
    assert_equal 'p1', spec.name
    assert_equal 'nginx:1', spec.image
    assert_equal ['A=b c'], spec.env
    assert_equal ['v:/data'], spec.binds
    assert_equal ['sh', '-c', 'echo hi'], spec.command
    assert_equal 'mkit', spec.network
    assert_equal '10.0.0.1', spec.dns
  end

  it 'marks the container as one of mkit (what a prune of containers goes by)' do
    assert_equal({ 'mkit.managed' => 'true' }, spec.labels)
  end

  describe 'environment of the pods' do
    def env_with(global)
      MKIt::Config.stubs(:fresh_section).with('pod').returns('environment' => global)
      described_class.new(name: 'p1', service: service(name: 'web', version: 2)).env
    end

    it 'adds the variables of every pod' do
      assert_equal ['OTEL=http://c:4317', 'A=b c'], env_with('OTEL' => 'http://c:4317')
    end

    it 'lets the environment of the service win over the one of every pod' do
      assert_equal ['A=b c'], env_with('A' => 'global')
    end
  end

  describe 'a variable that is a reference to a vault' do
    def spec_with(value, global = {})
      MKIt::Config.stubs(:fresh_section).with('pod').returns('environment' => global)
      config = [stub(ctype: MKIt::CType::ENVIRONMENT.to_s, key: 'DB_PASS', value: value)]
      described_class.new(name: 'p1', service: service(name: 'web', version: 2, service_config: config))
    end

    it 'is read from the vault when the container is described, and the service keeps the reference' do
      MKIt::Vault::Settings.stubs(:for).with('mkit').returns(stub('settings'))
      MKIt::Vault::Client.any_instance.stubs(:value).returns('p4ss')

      assert_equal ['DB_PASS=p4ss'], spec_with('vault://mkit/secret/db#PASS').env
    end

    it 'is read when it comes from the variables of every pod too' do
      MKIt::Vault::Settings.stubs(:for).with('mkit').returns(stub('settings'))
      MKIt::Vault::Client.any_instance.stubs(:value).returns('p4ss')
      config = [stub(ctype: MKIt::CType::ENVIRONMENT.to_s, key: 'A', value: 'b')]
      MKIt::Config.stubs(:fresh_section).with('pod').returns('environment' => { 'TOKEN' => 'vault://mkit/secret/t#T' })

      assert_equal ['TOKEN=p4ss', 'A=b'],
                   described_class.new(name: 'p1', service: service(name: 'web', version: 2, service_config: config)).env
    end

    it 'fails with the cause, and no value, when the vault cannot be read' do
      MKIt::Vault::Settings.stubs(:for).raises(MKIt::Vault::Error, "vault 'mkit' is not configured (mkit_config.yml has: none)")

      error = assert_raises(MKIt::Vault::Error) { spec_with('vault://mkit/secret/db#PASS').env }

      assert_equal "vault 'mkit' is not configured (mkit_config.yml has: none) (variable DB_PASS)", error.message
    end
  end

  it 'tolerates a service without config, volumes or command' do
    s = described_class.new(name: 'p', service: service(service_config: nil, volume: nil, command: nil))
    assert_empty s.env
    assert_empty s.binds
    assert_empty s.command
  end

  it 'has no limits without resources' do
    assert_nil spec.cpu_millicores
    assert_nil spec.memory_mib
    assert_nil spec.memory_swap_mib
  end

  it 'reads limits expressed as <n>m' do
    res = stub(cpu_limits: '500m', memory_limits: '512m', memory_swap_limits: nil, cpu_requests: nil, memory_requests: nil)
    s = described_class.new(name: 'p', service: service(resource: res))
    assert_equal 500, s.cpu_millicores
    assert_equal 512, s.memory_mib
    assert_nil s.memory_swap_mib
  end

  it 'reads the memory expressed as Mi or Gi' do
    res = stub(cpu_limits: nil, memory_limits: '1Gi', memory_swap_limits: '2048Mi', cpu_requests: nil, memory_requests: nil)
    s = described_class.new(name: 'p', service: service(resource: res))
    assert_equal [1024, 2048], [s.memory_mib, s.memory_swap_mib]
  end

  it 'turns the requests into cpu shares (1000m is 1024, never less than 2) and a memory reservation' do
    res = stub(cpu_limits: nil, memory_limits: nil, memory_swap_limits: nil, cpu_requests: '250m', memory_requests: '256Mi')
    s = described_class.new(name: 'p', service: service(resource: res))
    assert_equal [256, 256], [s.cpu_shares, s.memory_reservation_mib]
    tiny = stub(cpu_limits: nil, memory_limits: nil, memory_swap_limits: nil, cpu_requests: '1m', memory_requests: nil)
    assert_equal 2, described_class.new(name: 'p', service: service(resource: tiny)).cpu_shares
  end

  it 'has no requests without resources' do
    assert_nil spec.cpu_shares
    assert_nil spec.memory_reservation_mib
  end
end
