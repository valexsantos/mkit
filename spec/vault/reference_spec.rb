# frozen_string_literal: true

require 'spec_helper'
require 'mkit/vault/reference'

describe MKIt::Vault::Reference do
  it 'splits the vault, the mount, the path and the key' do
    ref = described_class.parse('vault://mkit/secret/db/api#PASS')

    assert_equal %w[mkit secret db/api PASS], [ref.name, ref.mount, ref.path, ref.key]
    assert_equal 'secret/db/api', ref.location
    assert_equal 'vault://mkit/secret/db/api#PASS', ref.to_s
  end

  it 'takes the first segment as the mount, whatever it is called' do
    ref = described_class.parse('vault://mkit/batatast/bla/ble/bli#PASS')

    assert_equal %w[batatast bla/ble/bli], [ref.mount, ref.path]
  end

  it 'knows what is a reference: a text that starts with vault://' do
    assert described_class.reference?('vault://mkit/secret/db#PASS')
    refute described_class.reference?('abc')
    refute described_class.reference?('see vault://mkit/secret/db#PASS')
    refute described_class.reference?(42)
    refute described_class.reference?(nil)
  end

  it 'refuses what has no mount, no path or no key' do
    ['vault://mkit#PASS', 'vault://mkit/secret#PASS', 'vault://mkit/secret/db', 'vault:///secret/db#PASS',
     'vault://mkit/secret/db#', 'vault://mkit//db#PASS', 'vault://mkit/secret/db/#PASS'].each do |text|
      error = assert_raises(MKIt::Vault::Error, text) { described_class.parse(text) }

      assert_match(/#{Regexp.escape(text)}/, error.message)
    end
  end

  it 'accepts a reference without a key when it is not required (list, remove)' do
    ref = described_class.parse('vault://mkit/secret/db', require_key: false)

    assert_nil ref.key
    assert_equal 'vault://mkit/secret/db', ref.to_s
    assert_raises(MKIt::Vault::Error) { described_class.parse('vault://mkit/secret', require_key: false) }
  end

  it 'takes the mount alone, or a path that ends with /, as a folder when it lists' do
    mount = described_class.parse('vault://mkit/secret', require_key: false, folder: true)
    mount_slash = described_class.parse('vault://mkit/secret/', require_key: false, folder: true)
    path = described_class.parse('vault://mkit/secret/db/', require_key: false, folder: true)

    assert_equal ['secret', '', 'secret/'], [mount.mount, mount.path, mount.location]
    assert_equal '', mount_slash.path
    assert_equal ['db', 'secret/db'], [path.path, path.location]
    assert_raises(MKIt::Vault::Error) { described_class.parse('vault://mkit', require_key: false, folder: true) }
  end
end
