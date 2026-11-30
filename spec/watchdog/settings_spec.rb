# frozen_string_literal: true

require 'spec_helper'
require 'mkit/watchdog/settings'

describe 'MKIt::Watchdog.settings' do
  it 'keeps the values the watchdog always had when the file says nothing' do
    settings = MKIt::Watchdog.settings({})
    assert_equal [1, 5, 300, 600], %w[tick backoff_base backoff_max stable_after].map { |name| settings.dig(name) }
    assert_equal({ 'interval' => 10, 'timeout' => 2, 'failure_threshold' => 3, 'success_threshold' => 1,
                   'initial_delay' => 0 }, settings.dig('probes'))
  end

  it 'takes the keys the file has and keeps the rest' do
    settings = MKIt::Watchdog.settings({ 'tick' => 2, 'probes' => { 'timeout' => 5 } })
    assert_equal 2, settings.dig('tick')
    assert_equal 5, settings.dig('probes', 'timeout')
    assert_equal 10, settings.dig('probes', 'interval')
  end

  it 'reads the watchdog section of the loaded configuration' do
    MKIt::Config.stubs(:section).with('watchdog').returns({ 'backoff_max' => 60 })
    assert_equal 60, MKIt::Watchdog.settings.dig('backoff_max')
  end

  it 'rejects a stable_after that is not a positive integer' do
    assert_raises(MKIt::InvalidConfigurationException) { MKIt::Watchdog.settings({ 'stable_after' => 0 }) }
  end

  it 'rejects a tick that is not a positive integer' do
    assert_raises(MKIt::InvalidConfigurationException) { MKIt::Watchdog.settings({ 'tick' => 0 }) }
  end
end
