# frozen_string_literal: true

require 'spec_helper'
require 'mkit/autoscaler/settings'
require 'mkit/config/env'

describe 'MKIt::Autoscaler.settings' do
  def settings(section = nil)
    MKIt::Autoscaler.settings(section)
  end

  def refused(section) = assert_raises(MKIt::InvalidConfigurationException) { settings(section) }

  it 'has the defaults when the file says nothing' do
    s = settings({})

    assert_equal [15, 10, 60], %w[interval tolerance warmup].map { |key| s.dig(key) }
  end

  it 'takes what the file says over the defaults, and keeps the rest' do
    s = settings({ 'interval' => 5, 'warmup' => 0 })

    assert_equal [5, 10, 0], %w[interval tolerance warmup].map { |key| s.dig(key) }
  end

  it 'refuses an interval that is not a whole number of seconds, 1 or more' do
    assert_match(/interval must be/, refused({ 'interval' => 0 }).message)
    assert_match(/interval must be/, refused({ 'interval' => 'x' }).message)
  end

  it 'refuses a tolerance outside 0..100 (a percentage)' do
    assert_match(/tolerance must be/, refused({ 'tolerance' => -1 }).message)
    assert_match(/tolerance must be at most 100/, refused({ 'tolerance' => 101 }).message)
    assert_equal 0, settings({ 'tolerance' => 0 }).dig('tolerance')
    assert_equal 100, settings({ 'tolerance' => 100 }).dig('tolerance')
  end

  it 'refuses a warm-up that is not a whole number of seconds, 0 or more' do
    assert_match(/warmup must be/, refused({ 'warmup' => -5 }).message)
  end

  it 'is set by the environment' do
    env = MKIt::Config::Env.new({ 'MKIT_HPA_INTERVAL' => '5', 'MKIT_HPA_TOLERANCE' => '20' }).to_h

    assert_equal({ 'hpa' => { 'interval' => 5, 'tolerance' => 20 } }, env)
  end
end
