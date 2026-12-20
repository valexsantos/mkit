# frozen_string_literal: true

require 'spec_helper'
require 'mkit/config/initializers/003_custom_exceptions'
require 'mkit/hpa/autoscale'

describe MKIt::HPA::Autoscale do
  def parse(section, cpu: '500m') = described_class.parse(section, requests_cpu: cpu)

  def refused(section, cpu: '500m') = assert_raises(MKIt::InvalidConfigurationException) { parse(section, cpu: cpu) }

  it 'is nothing without the block' do
    assert_nil parse(nil)
  end

  it 'has the defaults for an empty block' do
    autoscale = parse({})

    assert_equal [70, 30, 300], [autoscale.target, autoscale.scale_up_window, autoscale.scale_down_window]
  end

  it 'takes the target and the windows it is given' do
    autoscale = parse({ 'target' => 50, 'scale_up' => { 'window' => 0 }, 'scale_down' => { 'window' => 600 } })

    assert_equal [50, 0, 600], [autoscale.target, autoscale.scale_up_window, autoscale.scale_down_window]
  end

  it 'takes a target above 100 (a pod may use more than it requested)' do
    assert_equal 150, parse({ 'target' => 150 }).target
  end

  it 'needs the CPU request' do
    assert_match(/autoscale needs resources.requests.cpu/, refused({}, cpu: nil).message)
  end

  it 'refuses a target that is not a whole number, 1 or more' do
    [0, -1, 'x', 70.5, nil].each do |target|
      assert_match(/autoscale target must be a whole number, 1 or more/, refused({ 'target' => target }).message)
    end
  end

  it 'refuses a window that is not a whole number, 0 or more' do
    [-1, 'x', 1.5].each do |window|
      assert_match(/autoscale scale_up window must be a whole number, 0 or more/, refused({ 'scale_up' => { 'window' => window } }).message)
      assert_match(/autoscale scale_down window must be a whole number, 0 or more/, refused({ 'scale_down' => { 'window' => window } }).message)
    end
  end

  it 'refuses what it does not know, at any level' do
    assert_match(/autoscale has an unknown key 'cpu'/, refused({ 'cpu' => 70 }).message)
    assert_match(/autoscale scale_up has an unknown key 'delay'/, refused({ 'scale_up' => { 'delay' => 1 } }).message)
  end

  it 'refuses a block that is not a map' do
    assert_match(/autoscale must be a map/, refused('on').message)
  end
end
