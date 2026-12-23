# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require 'mkit/app/model/pod'
require 'mkit/app/model/mkit_job'
require_relative '../../db/migrate/010_pod_state'
require_relative '../../db/migrate/012_pod_probe_state'
require_relative '../../db/migrate/015_pod_desired_state'
require_relative '../../db/migrate/016_pod_startup_ok'
require_relative '../../db/migrate/017_pod_creation_error'
require_relative '../../db/migrate/019_pod_draining'
require_relative '../../db/migrate/024_pod_ready_at'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.text :restart_reasons, default: '{}', null: false
    t.text :tags, default: '[]', null: false
  end
  create_table :pods, force: true do |t|
    t.string :name
    t.string :exit_reason
    t.string :pod_id
    t.string :ip
    t.string :image
    t.string :status
    t.integer :service_id
  end
end
PodState.new.up
PodProbeState.new.up
PodDesiredState.new.up
PodStartupOk.new.up
PodCreationError.new.up
PodDraining.new.up
PodReadyAt.new.up

describe 'why a pod restarts' do
  let(:service) { Service.create!(name: 'web') }
  let(:pod) { Pod.create!(name: 'web-1', service_id: service.id) }

  before do
    Pod.delete_all
    Service.delete_all
    Service.any_instance.stubs(:probe).returns(nil)
  end

  describe Service do
    it 'counts the restarts by reason, and keeps the counts' do
      service.count_restart('liveness')
      service.count_restart('liveness')
      service.count_restart('oom')

      assert_equal({ 'liveness' => 2, 'oom' => 1 }, service.reload.restart_reasons)
    end

    it 'has none to begin with' do
      assert_equal({}, service.restart_reasons)
    end
  end

  describe Pod do
    it 'keeps the first reason it is given, and oom over any of them' do
      pod.note_exit('liveness')
      pod.note_exit('crash')

      assert_equal 'liveness', pod.reload.exit_reason

      pod.note_exit('oom', force: true)

      assert_equal 'oom', pod.reload.exit_reason
    end

    it 'does not count the first start' do
      pod.mark_started

      assert_equal 0, pod.restart_count
      assert_equal({}, service.reload.restart_reasons)
    end

    it 'counts a restart with the reason the container ended, and starts over' do
      pod.mark_started
      pod.note_exit('crash')
      pod.mark_started

      assert_equal 1, pod.reload.restart_count
      assert_equal({ 'crash' => 1 }, service.reload.restart_reasons)
      assert_nil pod.exit_reason
    end

    it 'says unknown when nobody saw why it ended' do
      pod.mark_started
      pod.mark_started

      assert_equal({ 'unknown' => 1 }, service.reload.restart_reasons)
    end

    it 'says requested when mkit stopped it' do
      pod.stubs(:container).returns(nil)
      pod.mark_started
      pod.halt
      pod.mark_started

      assert_equal({ 'requested' => 1 }, service.reload.restart_reasons)
    end

    it 'says how long it took to be ready since the container started, and nothing while it is not' do
      pod.update!(started_at: Time.utc(2026, 12, 23, 10, 0, 0))

      assert_nil pod.time_to_ready

      pod.update!(ready_at: Time.utc(2026, 12, 23, 10, 0, 42))

      assert_in_delta 42, pod.time_to_ready, 0.001
    end

    it 'ignores a readiness that is older than the start' do
      pod.update!(started_at: Time.utc(2026, 12, 23, 10, 0, 0), ready_at: Time.utc(2026, 12, 23, 9, 59, 0))

      assert_nil pod.time_to_ready
    end
  end
end
