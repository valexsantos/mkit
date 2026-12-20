# frozen_string_literal: true

require 'spec_helper'
require 'mkit/collector/settings'
require 'mkit/config/env'

describe 'MKIt::Collector.settings' do
  def settings(section = nil)
    MKIt::Collector.settings(section)
  end

  it 'has the defaults when the file says nothing' do
    s = settings({})

    assert_equal [15, 120, 60, 'calculated'], %w[interval window rate_window throttling].map { |key| s.dig(key) }
  end

  it 'takes what the file says over the defaults, and keeps the rest' do
    s = settings({ 'interval' => 5, 'window' => 60, 'rate_window' => 20, 'throttling' => 'cgroup' })

    assert_equal [5, 60, 20, 'cgroup'], %w[interval window rate_window throttling].map { |key| s.dig(key) }
  end

  it 'refuses an interval that is not a whole number of seconds' do
    assert_raises(MKIt::InvalidConfigurationException) { settings({ 'interval' => 0 }) }
  end

  it 'refuses a rate window shorter than the interval (it would never have two samples)' do
    error = assert_raises(MKIt::InvalidConfigurationException) { settings({ 'interval' => 15, 'rate_window' => 10 }) }

    assert_match(/rate_window/, error.message)
  end

  it 'refuses a rate window of one interval: the readings are a little more than an interval apart, so it never has two' do
    error = assert_raises(MKIt::InvalidConfigurationException) { settings({ 'interval' => 15, 'rate_window' => 15 }) }

    assert_match(/two intervals/, error.message)
  end

  it 'takes a rate window of two intervals' do
    assert_equal 30, settings({ 'interval' => 15, 'rate_window' => 30 }).dig('rate_window')
  end

  it 'refuses a rate window longer than the samples it keeps' do
    assert_raises(MKIt::InvalidConfigurationException) { settings({ 'window' => 60, 'rate_window' => 90 }) }
  end

  it 'refuses a window of less than two intervals' do
    assert_raises(MKIt::InvalidConfigurationException) { settings({ 'interval' => 15, 'window' => 20, 'rate_window' => 15 }) }
  end

  it 'refuses a throttling that is neither calculated nor cgroup' do
    error = assert_raises(MKIt::InvalidConfigurationException) { settings({ 'throttling' => 'both' }) }

    assert_match(/throttling/, error.message)
  end

  it 'is set by the environment' do
    env = MKIt::Config::Env.new({ 'MKIT_COLLECTOR_THROTTLING' => 'cgroup', 'MKIT_COLLECTOR_RATE_WINDOW' => '30' }).to_h

    assert_equal({ 'collector' => { 'throttling' => 'cgroup', 'rate_window' => 30 } }, env)
  end
end
