# frozen_string_literal: true

require 'spec_helper'
require 'mkit/settings'

describe MKIt::Settings do
  let(:defaults) { { 'tick' => 1, 'probes' => { 'interval' => 10, 'timeout' => 2 } } }

  it 'answers the defaults when the file has nothing' do
    assert_equal 1, described_class.new(defaults).dig('tick')
    assert_equal 1, described_class.new(defaults, nil).dig('tick')
  end

  it 'lets the file override a key' do
    assert_equal 3, described_class.new(defaults, { 'tick' => 3 }).dig('tick')
  end

  it 'merges the nested sections: the keys the file does not have keep their default' do
    settings = described_class.new(defaults, { 'probes' => { 'interval' => 30 } })
    assert_equal 30, settings.dig('probes', 'interval')
    assert_equal 2, settings.dig('probes', 'timeout')
  end

  it 'accepts the path as symbols' do
    assert_equal 10, described_class.new(defaults).dig(:probes, :interval)
  end

  it 'does not change the defaults it was given' do
    described_class.new(defaults, { 'probes' => { 'interval' => 30 } })
    assert_equal 10, defaults.dig('probes', 'interval')
  end

  describe '#require_integer' do
    it 'answers the value when it is an integer of at least the minimum' do
      assert_equal 1, described_class.new(defaults).require_integer(['tick'], 1)
    end

    it 'rejects a value below the minimum, or one that is not an integer' do
      [0, -1, 'x', 1.5, nil].each do |value|
        err = assert_raises(MKIt::InvalidConfigurationException) do
          described_class.new(defaults, { 'tick' => value }).require_integer(['tick'], 1)
        end
        assert_match(/tick must be an integer >= 1/, err.message)
      end
    end
  end
end
