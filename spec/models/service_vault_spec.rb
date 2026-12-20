# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.integer :version
  end
end

# a reference to a vault is checked when the service is created or updated, before anything is reserved or saved
describe Service do
  def definition(env)
    { 'service' => { 'name' => 'web', 'environment' => env } }
  end

  before { MKIt::Config.stubs(:fresh_section).with('vault').returns('mkit' => { 'address' => 'http://v' }) }

  describe '.create' do
    it 'refuses a vault that is not configured, reserving and saving nothing' do
      Pool.expects(:reserving).never
      Service.expects(:create_in_transaction).never

      error = assert_raises(MKIt::InvalidConfigurationException) do
        described_class.create(definition('DB_PASS' => 'vault://nope/secret/db#PASS'))
      end

      assert_match(/environment DB_PASS: vault 'nope' is not configured/, error.message)
    end

    it 'goes on with a reference to a vault that is configured, as it is written' do
      Pool.expects(:reserving).yields
      Service.stubs(:find_by_name).returns(nil)
      Service.expects(:create_in_transaction).with { |config| config['environment']['DB_PASS'] == 'vault://mkit/secret/db#PASS' }

      described_class.create(definition('DB_PASS' => 'vault://mkit/secret/db#PASS'))
    end

    it 'does not touch the vault: it only reads the configuration' do
      MKIt::Vault::Client.expects(:new).never
      Pool.stubs(:reserving)

      described_class.create(definition('DB_PASS' => 'vault://mkit/secret/db#PASS'))
    end
  end

  describe '#update!' do
    it 'refuses a malformed reference before the version changes' do
      service = described_class.new(name: 'web', version: 3)

      assert_raises(MKIt::InvalidConfigurationException) do
        service.update!(definition('DB_PASS' => 'vault://mkit/secret#PASS'))
      end
      assert_equal 3, service.version
    end
  end
end
