# frozen_string_literal: true

require 'spec_helper'
require 'mkit/jobs'

describe MKIt::Jobs do
  it 'looks at the queue every 10 s and runs up to 4 services at a time when the file says nothing' do
    settings = described_class.settings({})

    assert_equal [10, 4], %w[interval threads].map { |key| settings.dig(key) }
  end

  it 'reads the jobs section of the loaded configuration' do
    MKIt::Config.stubs(:section).with('jobs').returns({ 'threads' => 1 })

    assert_equal 1, described_class.settings.dig('threads')
  end

  [{ 'interval' => 0 }, { 'threads' => 0 }, { 'threads' => 'many' }, { 'interval' => 1.5 }].each do |section|
    it "rejects #{section}" do
      assert_raises(MKIt::InvalidConfigurationException) { described_class.settings(section) }
    end
  end
end
