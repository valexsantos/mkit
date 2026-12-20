# frozen_string_literal: true

require 'spec_helper'
require 'mkit/vault/client'
require 'mkit/vault/reference'
require 'mkit/vault/settings'

describe MKIt::Vault::Client do
  def settings(address, **over)
    MKIt::Vault::Settings.new('mkit', { 'address' => address, 'token' => 's.tok' }.merge(over))
  end

  def ref(text = 'vault://mkit/secret/db/api#PASS', **options)
    MKIt::Vault::Reference.parse(text, **options)
  end

  let(:v2_secret) { { 'data' => { 'data' => { 'PASS' => 'p4ss', 'USER' => 'app' }, 'metadata' => { 'version' => 3 } } } }

  describe 'reading (KV v2)' do
    it 'asks /v1/<mount>/data/<path> with the token and returns the keys of the secret' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, requests|
        keys = described_class.new(settings(address)).read(ref)

        assert_equal({ 'PASS' => 'p4ss', 'USER' => 'app' }, keys)
        assert_equal 's.tok', requests.first[:headers]['x-vault-token']
      end
    end

    it 'gives the value of the key of the reference' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, _|
        assert_equal 'p4ss', described_class.new(settings(address)).value(ref)
      end
    end

    it 'says the key that is missing, with the place and no value' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).value(ref('vault://mkit/secret/db/api#NOPE')) }

        assert_equal "vault 'mkit': secret/db/api has no key 'NOPE'", error.message
      end
    end
  end

  describe 'reading (KV v1)' do
    it 'asks /v1/<mount>/<path> and reads data' do
      with_fake_vault({ ['GET', '/v1/secret/db/api'] => [200, { 'data' => { 'PASS' => 'old' } }] }) do |address, _|
        assert_equal 'old', described_class.new(settings(address, 'kv_version' => 1)).value(ref)
      end
    end
  end

  describe 'what goes wrong' do
    it 'says it when the secret is not there' do
      with_fake_vault({}) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': there is no secret at secret/db/api (404)", error.message
      end
    end

    it 'says it when the token cannot read it, and never the token' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [403, { 'errors' => ['permission denied'] }] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': the token cannot read secret/db/api (403)", error.message
        refute_includes error.message, 's.tok'
      end
    end

    it 'says the status and what the vault said for the others' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [503, { 'errors' => ['Vault is sealed'] }] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': secret/db/api answered 503: Vault is sealed", error.message
      end
    end

    it 'says it when the vault cannot be reached' do
      error = assert_raises(MKIt::Vault::Error) { described_class.new(settings('http://127.0.0.1:1')).read(ref) }

      assert_match(%r{\Avault 'mkit' is not reachable at http://127.0.0.1:1: }, error.message)
    end

    it 'does not put a value of the answer in an error of another kind' do
      body = { 'data' => { 'data' => 'not a map' } }
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, body] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': secret/db/api has an answer mkit does not understand", error.message
      end
    end
  end
end
