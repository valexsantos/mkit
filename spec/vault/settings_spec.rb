# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'mkit/vault/settings'

describe MKIt::Vault::Settings do
  let(:section) { { 'mkit' => { 'address' => 'http://127.0.0.1:8200', 'token' => 's.abc' } } }

  it 'has the address and the token, and the defaults of the rest' do
    settings = described_class.for('mkit', section: section)

    assert_equal 'http://127.0.0.1:8200', settings.address
    assert_equal 's.abc', settings.token
    assert_equal 2, settings.kv_version
    assert_equal 5, settings.timeout
    assert_nil settings.ca_file
    assert_equal false, settings.insecure
    assert_equal 'mkit', settings.name
  end

  it 'accepts insecure: true and refuses what is not a boolean' do
    section['mkit']['insecure'] = true

    assert described_class.for('mkit', section: section).insecure

    section['mkit']['insecure'] = 'yes'
    error = assert_raises(MKIt::Vault::Error) { described_class.for('mkit', section: section) }
    assert_match(/insecure must be true or false/, error.message)
  end

  it 'reads the section of the file again each time (a change needs no restart)' do
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'mkit_config.yml')
      File.write(file, { 'mkit' => { 'vault' => { 'mkit' => { 'address' => 'http://a:8200', 'token' => 't' } } } }.to_yaml)
      MKIt::Config.load_yml!(file, env: {})

      assert_equal 'http://a:8200', described_class.for('mkit').address

      File.write(file, { 'mkit' => { 'vault' => { 'mkit' => { 'address' => 'https://b:8200', 'token' => 't', 'insecure' => true } } } }.to_yaml)
      settings = described_class.for('mkit')

      assert_equal ['https://b:8200', true], [settings.address, settings.insecure]
    end
  end

  it 'takes what the vault says over the defaults' do
    section['mkit'].merge!('kv_version' => 1, 'timeout' => 9, 'ca_file' => '/ca.pem')
    settings = described_class.for('mkit', section: section)

    assert_equal [1, 9, '/ca.pem'], [settings.kv_version, settings.timeout, settings.ca_file]
  end

  it 'reads the token of a file, stripped, each time it is asked' do
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'token')
      File.write(file, "s.fromfile\n")
      settings = described_class.for('mkit', section: { 'mkit' => { 'address' => 'http://v', 'token_file' => file } })

      assert_equal 's.fromfile', settings.token
      File.write(file, "s.rotated\n")

      assert_equal 's.rotated', settings.token
    end
  end

  it 'says a vault that is not configured, naming the ones that are' do
    error = assert_raises(MKIt::Vault::Error) { described_class.for('nope', section: section) }

    assert_equal "vault 'nope' is not configured (mkit_config.yml has: mkit)", error.message
    assert_match(/has: none/, assert_raises(MKIt::Vault::Error) { described_class.for('x', section: {}) }.message)
  end

  it 'refuses a vault without address, with a kv_version that is not 1 or 2, or a timeout that is not positive' do
    assert_match(/no address/, assert_raises(MKIt::Vault::Error) { described_class.for('a', section: { 'a' => {} }) }.message)
    assert_match(/kv_version/, assert_raises(MKIt::Vault::Error) do
      described_class.for('a', section: { 'a' => { 'address' => 'http://v', 'kv_version' => 3 } })
    end.message)
    assert_match(/timeout/, assert_raises(MKIt::Vault::Error) do
      described_class.for('a', section: { 'a' => { 'address' => 'http://v', 'timeout' => 0 } })
    end.message)
  end

  it 'says it when there is no token, or the file of the token cannot be read, without the content' do
    none = described_class.for('mkit', section: { 'mkit' => { 'address' => 'http://v' } })
    missing = described_class.for('mkit', section: { 'mkit' => { 'address' => 'http://v', 'token_file' => '/no/such' } })

    assert_match(/has no token/, assert_raises(MKIt::Vault::Error) { none.token }.message)
    assert_match(%r{cannot read the token file /no/such}, assert_raises(MKIt::Vault::Error) { missing.token }.message)
  end

  it 'lists the names of the vaults' do
    assert_equal %w[a b], described_class.names({ 'a' => {}, 'b' => {} })
    assert_equal [], described_class.names(nil)
  end
end
