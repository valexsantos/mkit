# frozen_string_literal: true

require 'spec_helper'
require 'mkit/termination'

describe MKIt::Termination do
  Svc = Struct.new(:drain_seconds, :termination_grace_seconds)

  describe '.settings' do
    it 'drains 5 s and gives 5 s to exit when the file says nothing' do
      settings = described_class.settings({})

      assert_equal [5, 5], %w[drain_seconds termination_grace_seconds].map { |key| settings.dig(key) }
    end

    it 'reads the pod section of the loaded configuration' do
      MKIt::Config.stubs(:section).with('pod').returns({ 'drain_seconds' => 0 })

      assert_equal 0, described_class.settings.dig('drain_seconds')
    end

    [{ 'drain_seconds' => -1 }, { 'termination_grace_seconds' => 'long' }, { 'drain_seconds' => 1.5 }].each do |section|
      it "rejects #{section}" do
        assert_raises(MKIt::InvalidConfigurationException) { described_class.settings(section) }
      end
    end
  end

  describe '.policy' do
    let(:settings) { described_class.settings('drain_seconds' => 8, 'termination_grace_seconds' => 20) }

    it 'takes what the service says, the configured value for the rest' do
      policy = described_class.policy(Svc.new(60, nil), settings)

      assert_equal [60, 20], [policy.drain_seconds, policy.termination_grace_seconds]
    end

    it 'lets a service turn the drain off' do
      assert_equal 0, described_class.policy(Svc.new(0, nil), settings).drain_seconds
    end
  end

  describe '.validate' do
    it 'accepts a service without the keys, and zero' do
      assert described_class.validate({})
      assert described_class.validate('drain_seconds' => 0, 'termination_grace_seconds' => 0)
    end

    [{ 'drain_seconds' => -1 }, { 'termination_grace_seconds' => '5s' }, { 'drain_seconds' => 2.5 }].each do |config|
      it "rejects #{config} naming the key" do
        error = assert_raises(MKIt::InvalidConfigurationException) { described_class.validate(config) }
        assert_match(/#{config.keys.first}/, error.message)
      end
    end
  end
end
