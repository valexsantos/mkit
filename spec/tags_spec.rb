# frozen_string_literal: true

require 'spec_helper'
require 'mkit/tags'

describe MKIt::Tags do
  it 'takes a list or a text with commas, and nothing is none' do
    assert_equal %w[a b], described_class.parse(%w[a b])
    assert_equal %w[a b], described_class.parse('a, b')
    assert_equal [], described_class.parse(nil)
  end

  it 'takes lower case letters, digits, dot, dash and underscore, up to 16 characters' do
    assert_equal ['load-test.v_2'], described_class.parse('load-test.v_2')
    assert_equal ['a' * 16], described_class.parse('a' * 16)
  end

  ['Upper', 'with space', '-dash', '', 'a' * 17, 'ç'].each do |bad|
    it "rejects #{bad.inspect}" do
      assert_raises(MKIt::InvalidConfigurationException) { described_class.parse([bad]) }
    end
  end

  it 'allows ten tags and not eleven' do
    assert_equal 10, described_class.parse((1..10).map { |i| "t#{i}" }).size
    assert_raises(MKIt::InvalidConfigurationException) { described_class.parse((1..11).map { |i| "t#{i}" }) }
  end
end
