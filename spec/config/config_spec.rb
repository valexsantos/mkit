# frozen_string_literal: true

require 'spec_helper'
require 'mkit/config/config'
require 'mkit/workflow/pod_workflows'

describe MKIt::Config do
  let(:file) { File.join(Dir.mktmpdir, 'mkit_config.yml') }

  before do
    File.write(file, { 'mkit' => { 'haproxy' => { 'config_dir' => '/etc/haproxy' } } }.to_yaml)
    described_class.load_yml!(file, env: {})
  end

  it 'exposes the mkit section as a plain hash' do
    assert_instance_of Hash, described_class.mkit
    assert_equal '/etc/haproxy', described_class.mkit.dig('haproxy', 'config_dir')
  end

  it 'keeps the path of the loaded file' do
    assert_equal file, described_class.config_file
  end

  describe '.fresh_section' do
    it 'answers what the file has now, not what it had when it was loaded' do
      File.write(file, { 'mkit' => { 'pod' => { 'environment' => { 'A' => 'b' } } } }.to_yaml)

      assert_equal({ 'environment' => { 'A' => 'b' } }, described_class.fresh_section('pod'))
      assert_equal({}, described_class.section('pod'))
    end

    it 'is {} for a section the file does not have, or an empty file' do
      assert_equal({}, described_class.fresh_section('pod'))
      File.write(file, '')
      assert_equal({}, described_class.fresh_section('pod'))
    end

    it 'falls back to the loaded copy when the file is gone' do
      File.delete(file)

      assert_equal({ 'config_dir' => '/etc/haproxy' }, described_class.fresh_section('haproxy'))
    end
  end

  describe '.section' do
    it 'answers a section of the mkit configuration' do
      assert_equal({ 'config_dir' => '/etc/haproxy' }, described_class.section('haproxy'))
    end

    it 'answers an empty hash for a section the file does not have' do
      assert_equal({}, described_class.section('watchdog'))
    end
  end

  describe 'the environment' do
    def write_file(mkit)
      File.write(file, { 'mkit' => mkit }.to_yaml)
    end

    it 'wins over the file' do
      write_file('name' => 'green')
      described_class.load_yml!(file, env: { 'MKIT_NAME' => 'blue' })

      assert_equal 'blue', described_class.setting('name')
      assert_equal 'blue', described_class.mkit['name']
    end

    it 'leaves the keys the environment does not set as the file has them' do
      write_file('name' => 'green', 'haproxy' => { 'config_dir' => '/etc/haproxy' })
      described_class.load_yml!(file, env: { 'MKIT_HAPROXY_CTRL_RELOAD' => 'reload it' })

      assert_equal 'green', described_class.setting('name')
      assert_equal({ 'config_dir' => '/etc/haproxy', 'ctrl' => { 'reload' => 'reload it' } },
                   described_class.section('haproxy'))
    end

    it 'merges a section: the keys of both, the environment winning' do
      write_file('pod' => { 'drain_seconds' => 1, 'termination_grace_seconds' => 2 })
      described_class.load_yml!(file, env: { 'MKIT_POD_DRAIN_SECONDS' => '9' })

      assert_equal({ 'drain_seconds' => 9, 'termination_grace_seconds' => 2 }, described_class.section('pod'))
    end

    it 'gives a section that only the environment has' do
      described_class.load_yml!(file, env: { 'MKIT_JOBS_THREADS' => '2' })

      assert_equal({ 'threads' => 2 }, described_class.section('jobs'))
    end

    it 'is in the fresh section too, over what the file has now' do
      write_file('pod' => { 'environment' => { 'A' => 'file', 'B' => 'file' } })
      described_class.load_yml!(file, env: { 'MKIT_POD_ENVIRONMENT_A' => 'env' })
      write_file('pod' => { 'environment' => { 'A' => 'file', 'B' => 'changed' } })

      assert_equal({ 'environment' => { 'A' => 'env', 'B' => 'changed' } }, described_class.fresh_section('pod'))
    end

    it 'replaces the list of clients of the file' do
      write_file('clients' => [{ 'id' => 'from-file' }])
      described_class.load_yml!(file, env: { 'MKIT_CLIENTS' => 'a,b' })

      assert_equal [{ 'id' => 'a' }, { 'id' => 'b' }], described_class.fresh_section('clients')
      assert_equal %w[a b], described_class.client_ids
    end

    it 'keeps the clients of the file, read again, when the environment has none' do
      write_file('clients' => [{ 'id' => 'one' }])
      described_class.load_yml!(file, env: {})
      write_file('clients' => [{ 'id' => 'two' }])

      assert_equal %w[two], described_class.client_ids
    end

    it 'has no client at all without them in the file or the environment' do
      assert_equal [], described_class.client_ids
    end

    it 'ignores a client without an id' do
      write_file('clients' => [{ 'id' => nil }, { 'id' => '' }, { 'other' => 'x' }, { 'id' => 'ok' }])
      described_class.load_yml!(file, env: {})

      assert_equal %w[ok], described_class.client_ids
    end

    it 'keeps the warnings of the variables it could not use' do
      described_class.load_yml!(file, env: { 'MKIT_MY_NETWORK_IPP' => '1' })

      assert_equal 1, described_class.warnings.size
      assert_match(/MKIT_MY_NETWORK_IPP/, described_class.warnings.first)
    end

    it 'knows the steps of the workflow definitions' do
      described_class.load_yml!(file, env: { 'MKIT_WORKFLOW_STEPS_CREATE_POD_RUN_CONTAINER_RETRIES' => '3' })

      assert_empty described_class.warnings
      assert_equal 3, described_class.section('workflow').dig('steps', 'create_pod', 'run_container', 'retries')
    end
  end
end
