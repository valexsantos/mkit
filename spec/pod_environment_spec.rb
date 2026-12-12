# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'
require 'mkit/pod_environment'

describe MKIt::PodEnvironment do
  let(:service) { stub(name: 'web', version: 3) }

  def values(section)
    described_class.for(service: service, pod_name: 'p1', section: section)
  end

  it 'is empty without a section or without variables' do
    assert_empty values({})
    assert_empty values('drain_seconds' => 5)
    assert_empty values('environment' => nil)
  end

  it 'gives every value as text' do
    result = values('environment' => { 'A' => 'x', 'N' => 4317, 'B' => true })

    assert_equal({ 'A' => 'x', 'N' => '4317', 'B' => 'true' }, result)
  end

  it 'expands the name and the version of the service and the name of the pod' do
    result = values('environment' => { 'R' => 'service.name=${service.name},v=${service.version},id=${pod.name}' })

    assert_equal 'service.name=web,v=3,id=p1', result['R']
  end

  it 'does not need the service when nothing is expanded' do
    result = described_class.for(service: nil, pod_name: 'p1', section: { 'environment' => { 'A' => 'x' } })

    assert_equal({ 'A' => 'x' }, result)
  end

  it 'refuses a name it does not know' do
    error = assert_raises(MKIt::InvalidConfigurationException) { values('environment' => { 'A' => '${nope}' }) }

    assert_includes error.message, 'mkit.pod.environment.A'
    assert_includes error.message, 'nope'
  end

  it 'refuses an environment that is not a map' do
    assert_raises(MKIt::InvalidConfigurationException) { values('environment' => %w[A=b]) }
  end

  it 'refuses a name that is not a variable name' do
    error = assert_raises(MKIt::InvalidConfigurationException) { values('environment' => { 'A-B' => 'x' }) }

    assert_includes error.message, 'A-B'
  end

  it 'refuses a value that is not a scalar' do
    assert_raises(MKIt::InvalidConfigurationException) { values('environment' => { 'A' => %w[x] }) }
  end

  describe 'read from the file when the container is created' do
    def write(file, env)
      File.write(file.path, { 'mkit' => { 'pod' => { 'environment' => env } } }.to_yaml)
    end

    it 'sees the changes of the file without the daemon being restarted' do
      Tempfile.create('mkit_config') do |file|
        MKIt::Config.load_yml!(file.path) if File.write(file.path, {}.to_yaml)
        assert_empty described_class.for(service: service, pod_name: 'p1')

        write(file, 'A' => 'now')

        assert_equal({ 'A' => 'now' }, described_class.for(service: service, pod_name: 'p1'))
      end
    end
  end

  describe 'what the environment of the daemon gives' do
    def load_with(env)
      file = Tempfile.new('mkit_config')
      File.write(file.path, { 'mkit' => { 'pod' => { 'environment' => { 'FROM_FILE' => 'f', 'BOTH' => 'file' } } } }.to_yaml)
      MKIt::Config.load_yml!(file.path, env: env)
      file
    end

    it 'gives the pods the MKIT_POD_ENVIRONMENT_* variables, next to the file, the service winning' do
      file = load_with('MKIT_POD_ENVIRONMENT_OTEL_X' => '1', 'MKIT_POD_ENVIRONMENT_BOTH' => 'env')
      result = described_class.for(service: service, pod_name: 'p1')

      assert_equal({ 'FROM_FILE' => 'f', 'OTEL_X' => '1', 'BOTH' => 'env' }, result)
    ensure
      file&.close!
    end

    it 'never gives the pods the other variables of the daemon, the client ids included' do
      file = load_with('MKIT_CLIENTS' => 'secret', 'MKIT_NAME' => 'blue', 'PATH' => '/bin', 'HOME' => '/root')
      result = described_class.for(service: service, pod_name: 'p1')

      assert_equal %w[BOTH FROM_FILE], result.keys.sort
      refute_includes result.values.join, 'secret'
    ensure
      file&.close!
    end
  end
end
