# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/pod'
require_relative '../../db/migrate/010_pod_state'

ActiveRecord::Schema.define do
  create_table :pods, force: true do |t|
    t.string :name
    t.string :pod_id
    t.string :ip
    t.string :image
    t.string :status
    t.integer :service_id
  end
end
PodState.new.up

# live / ready are always part of the pod state, with or without probes
describe Pod do
  let(:pod) { described_class.create!(name: 'web', ip: '10.0.0.5') }

  def info(running:)
    MKIt::Container::Info.new(id: 'abc', name: 'web', running: running)
  end

  describe 'state columns' do
    it 'starts not live, not ready and without restarts' do
      refute pod.live?
      refute pod.ready?
      assert_equal 0, pod.restart_count
      assert_nil pod.started_at
      assert_nil pod.last_exit_code
    end
  end

  describe '#sync_state' do
    it 'is live and ready when the container runs and the pod has an ip' do
      pod.sync_state(info(running: true))
      assert pod.live?
      assert pod.ready?
    end

    it 'is live but not ready while the pod has no ip' do
      pod.update!(ip: nil)
      pod.sync_state(info(running: true))
      assert pod.live?
      refute pod.ready?
    end

    it 'a stopped pod keeps its ip but is neither live nor ready' do
      pod.update!(live: true, ready: true)
      pod.sync_state(info(running: false))
      refute pod.live?
      refute pod.ready?
      assert_equal '10.0.0.5', pod.ip
    end

    it 'is neither live nor ready when the container does not exist' do
      pod.update!(live: true, ready: true)
      pod.sync_state(nil)
      refute pod.live?
      refute pod.ready?
    end

    it 'persists the state' do
      pod.sync_state(info(running: true))
      assert described_class.find(pod.id).ready?
    end

    it 'returns true only when ready changed' do
      assert pod.sync_state(info(running: true))
      refute pod.sync_state(info(running: true))
      assert pod.sync_state(info(running: false))
    end

    it 'does not report a change when only live changed' do
      pod.update!(ip: nil)
      refute pod.sync_state(info(running: true))
      assert pod.live?
    end
  end
end
