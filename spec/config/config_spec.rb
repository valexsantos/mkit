# frozen_string_literal: true

require 'spec_helper'
require 'mkit/config/config'

describe MKIt::Config do
  let(:file) { File.join(Dir.mktmpdir, 'mkit_config.yml') }

  before do
    File.write(file, { 'mkit' => { 'haproxy' => { 'config_dir' => '/etc/haproxy' } } }.to_yaml)
    described_class.load_yml!(file)
  end

  it 'exposes the mkit section as a plain hash' do
    assert_instance_of Hash, described_class.mkit
    assert_equal '/etc/haproxy', described_class.mkit.dig('haproxy', 'config_dir')
  end

  it 'keeps the path of the loaded file' do
    assert_equal file, described_class.config_file
  end

  describe '.section' do
    it 'answers a section of the mkit configuration' do
      assert_equal({ 'config_dir' => '/etc/haproxy' }, described_class.section('haproxy'))
    end

    it 'answers an empty hash for a section the file does not have' do
      assert_equal({}, described_class.section('watchdog'))
    end
  end
end
