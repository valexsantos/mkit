# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require_relative '../../db/migrate/011_create_probes'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.string :pods_network
  end
end
CreateProbes.new.up

describe Service do
  let(:service) { described_class.create!(name: 'web') }
  let(:section) { { 'liveness' => { 'type' => 'http', 'port' => 80 }, 'readiness' => { 'type' => 'cmd', 'command' => 'ok' } } }

  before do
    Probe.delete_all
    Service.delete_all
  end

  describe '#configure_probes' do
    it 'keeps the configured probes' do
      service.configure_probes(OpenStruct.new(probes: section))
      assert_equal %w[liveness readiness], service.probes.map(&:kind)
    end

    it 'replaces the previous ones' do
      service.configure_probes(OpenStruct.new(probes: section))
      service.configure_probes(OpenStruct.new(probes: { 'liveness' => { 'type' => 'cmd', 'command' => 'x' } }))
      assert_equal ['liveness'], service.reload.probes.map(&:kind)
    end

    it 'clears them when the section is gone' do
      service.configure_probes(OpenStruct.new(probes: section))
      service.configure_probes(OpenStruct.new)
      assert_empty service.reload.probes
    end
  end

  describe '#probe' do
    before { service.configure_probes(OpenStruct.new(probes: section)) }

    it 'finds the probe of a kind, by name or symbol' do
      assert_equal 'http', service.probe(:liveness).probe_type
      assert_equal 'cmd', service.probe('readiness').probe_type
    end

    it 'is nil for a kind that is not configured' do
      service.configure_probes(OpenStruct.new)
      assert_nil service.probe(:readiness)
    end
  end
end
