# frozen_string_literal: true

require 'spec_helper'
require 'mkit/vault/resolver'
require 'mkit/exceptions'

describe MKIt::Vault::Resolver do
  let(:client) { stub('client') }
  let(:clients) { ->(name) { name == 'mkit' ? client : raise(MKIt::Vault::Error, "vault '#{name}' is not configured") } }
  let(:section) { { 'mkit' => { 'address' => 'http://v' } } }

  describe '.resolve' do
    it 'replaces the values that are a reference by what the vault says, and only those' do
      client.expects(:value).with { |ref| ref.to_s == 'vault://mkit/secret/db/api#PASS' }.returns('p4ss')
      env = { 'DB_PASS' => 'vault://mkit/secret/db/api#PASS', 'DB_USER' => 'app', 'PORT' => 5432,
              'NOTE' => 'see vault://mkit/secret/db/api#PASS' }

      assert_equal({ 'DB_PASS' => 'p4ss', 'DB_USER' => 'app', 'PORT' => 5432, 'NOTE' => 'see vault://mkit/secret/db/api#PASS' },
                   described_class.resolve(env, client_for: clients))
    end

    it 'reads a reference that is used twice only once' do
      client.expects(:value).once.returns('p4ss')
      env = { 'A' => 'vault://mkit/secret/db#PASS', 'B' => 'vault://mkit/secret/db#PASS' }

      assert_equal({ 'A' => 'p4ss', 'B' => 'p4ss' }, described_class.resolve(env, client_for: clients))
    end

    it 'touches no vault when there is no reference' do
      assert_equal({ 'A' => 'b' }, described_class.resolve({ 'A' => 'b' }, client_for: ->(_) { flunk 'no vault expected' }))
    end

    it 'says which variable could not be read, with what the vault said and no value' do
      client.stubs(:value).raises(MKIt::Vault::Error, "vault 'mkit': the token cannot read secret/db (403)")
      error = assert_raises(MKIt::Vault::Error) do
        described_class.resolve({ 'DB_PASS' => 'vault://mkit/secret/db#PASS' }, client_for: clients)
      end

      assert_equal "vault 'mkit': the token cannot read secret/db (403) (variable DB_PASS)", error.message
    end

    it 'says it for a reference that is malformed, naming the variable' do
      error = assert_raises(MKIt::Vault::Error) { described_class.resolve({ 'X' => 'vault://mkit#K' }, client_for: clients) }

      assert_match(/variable X/, error.message)
    end
  end

  describe '.validate' do
    it 'accepts references to the vaults that are configured, reading nothing' do
      described_class.validate({ 'A' => 'vault://mkit/secret/db#PASS', 'B' => 'plain' }, section: section)
    end

    it 'accepts a definition without environment' do
      described_class.validate(nil, section: section)
    end

    it 'refuses a vault that is not configured, as a 400 that names the variable and the vaults there are' do
      error = assert_raises(MKIt::InvalidConfigurationException) do
        described_class.validate({ 'A' => 'vault://nope/secret/db#PASS' }, section: section)
      end

      assert_equal 400, error.error_code
      assert_match(/environment A: vault 'nope' is not configured \(mkit_config.yml has: mkit\)/, error.message)
    end

    it 'refuses a reference that is malformed' do
      error = assert_raises(MKIt::InvalidConfigurationException) do
        described_class.validate({ 'A' => 'vault://mkit/secret#PASS' }, section: section)
      end

      assert_match(/environment A: /, error.message)
    end
  end
end
