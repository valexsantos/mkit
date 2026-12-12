# frozen_string_literal: true

require 'spec_helper'
require 'mkit/utils'
require 'mkit/exceptions'

# `me` names this MKIt on the machine: the pool, the interface (<name>0), the interfaces of the services (v<name><n>) and
# the default network of the pods. Another MKIt on the same machine needs another one.
describe MKIt::Utils do
  let(:file) { File.join(Dir.mktmpdir, 'mkit_config.yml') }

  def configure(mkit)
    File.write(file, { 'mkit' => mkit }.to_yaml)
    MKIt::Config.load_yml!(file)
  end

  after { MKIt::Config.instance_variable_set(:@config, nil) }

  describe '.me' do
    it 'is mkit when no configuration was loaded' do
      MKIt::Config.instance_variable_set(:@config, nil)

      assert_equal 'mkit', described_class.me
    end

    it 'is mkit when the configuration does not name it' do
      configure('my_network' => { 'ip' => '10.210.198.1' })

      assert_equal 'mkit', described_class.me
    end

    it 'is the name of the configuration' do
      configure('name' => 'blue')

      assert_equal 'blue', described_class.me
    end

    it 'takes up to 8 characters, letters and digits' do
      configure('name' => 'mkit2024')

      assert_equal 'mkit2024', described_class.me
    end

    ['toolongname', 'MKIT', 'my-mkit', 'my_mkit', '2mkit', '', 'a b', 12].each do |bad|
      it "refuses #{bad.inspect}" do
        configure('name' => bad)

        error = assert_raises(MKIt::InvalidConfigurationException) { described_class.me }
        assert_match(/mkit\.name/, error.message)
      end
    end
  end
end
