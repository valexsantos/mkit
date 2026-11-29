# frozen_string_literal: true

require 'spec_helper'
require 'mkit/workflow/settings'

describe 'MKIt::Workflow.settings' do
  it 'keeps the values the workflows always had when the file says nothing' do
    settings = MKIt::Workflow.settings({})
    assert_equal [7, 5, 300], %w[retention_days timer_interval ready_timeout].map { |name| settings.dig(name) }
    assert_equal({ 'retries' => 0, 'backoff' => 5 }, settings.dig('defaults'))
    assert_equal({}, settings.dig('steps'))
  end

  it 'takes the retries of a workflow step' do
    section = { 'steps' => { 'create_pod' => { 'run_container' => { 'retries' => 2, 'backoff' => 10 } } } }
    assert_equal 2, MKIt::Workflow.settings(section).dig('steps', 'create_pod', 'run_container', 'retries')
  end

  it 'reads the workflow section of the loaded configuration' do
    MKIt::Config.stubs(:section).with('workflow').returns({ 'ready_timeout' => 60 })
    assert_equal 60, MKIt::Workflow.settings.dig('ready_timeout')
  end

  [
    { 'retention_days' => 0 },
    { 'timer_interval' => 'fast' },
    { 'defaults' => { 'retries' => -1 } },
    { 'defaults' => { 'backoff' => 0 } },
    { 'steps' => { 'create_pod' => { 'run_container' => { 'retries' => 'x' } } } },
    { 'steps' => { 'create_pod' => { 'run_container' => { 'backoff' => 0 } } } }
  ].each do |section|
    it "rejects #{section}" do
      assert_raises(MKIt::InvalidConfigurationException) { MKIt::Workflow.settings(section) }
    end
  end
end
