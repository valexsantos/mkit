# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/workflow_run'
require 'mkit/workflow/definition'
require 'mkit/workflow/engine'
require_relative '../../db/migrate/013_create_workflow_runs'
require_relative '../../db/migrate/014_workflow_run_attempts'

CreateWorkflowRuns.new.up unless ActiveRecord::Base.connection.table_exists?(:workflow_runs)
WorkflowRunAttempts.new.up unless WorkflowRun.column_names.include?('attempts')
WorkflowRun.reset_column_information
class MkitJob; end unless defined?(MkitJob)

# a step that pauses for `ctx['seconds']` (none: it goes on), then a step that records it ran
class PauseFlow < MKIt::Workflow::Definition
  workflow_name 'pause'
  attr_reader :calls

  def initialize
    super
    @calls = []
  end

  step :before do |_ctx|
    @calls << :before
  end

  step :settle, compensate: :undo_settle do |ctx|
    @calls << :settle
    pause(ctx['seconds']) if ctx['seconds'].positive?
  end

  step :after do |_ctx|
    @calls << :after
  end

  def undo_settle(_ctx)
    @calls << :undo_settle
  end
end

describe 'a step that pauses' do
  let(:t0) { Time.utc(2026, 12, 1, 10, 0, 0) }
  let(:flow) { PauseFlow.new }
  let(:engine) { MKIt::Workflow::Engine.new(definitions: [flow], clock: -> { t0 }) }

  before do
    WorkflowRun.delete_all
    MkitJob.stubs(:publish)
  end

  it 'goes on at once when there is nothing to wait for' do
    run = engine.start('pause', { 'seconds' => 0 })

    assert_equal %i[before settle after], flow.calls
    assert_equal WorkflowRun::COMPLETED, run.reload.status
  end

  it 'parks the workflow without holding a thread, due in that many seconds' do
    run = engine.start('pause', { 'seconds' => 5 }).reload

    assert_equal WorkflowRun::WAITING, run.status
    assert_equal t0 + 5, run.wait_until
    assert_equal %i[before settle], flow.calls
  end

  describe '#wake_due' do
    let(:parked) { engine.start('pause', { 'seconds' => 5 }) }

    before { parked }

    it 'queues the pause that is over, and the workflow goes on with the next step' do
      MkitJob.expects(:publish).with(topic: :workflow_run, service_id: parked.service_id, data: { 'workflow_id' => parked.id })

      assert_equal [parked.id], engine.wake_due(t0 + 5).map(&:id)
      engine.advance(parked.id)

      assert_equal %i[before settle after], flow.calls
      assert_equal WorkflowRun::COMPLETED, parked.reload.status
    end

    it 'leaves a pause that is not over' do
      assert_empty engine.wake_due(t0 + 4)
      assert_equal WorkflowRun::WAITING, parked.reload.status
    end

    it 'does not undo the step that paused: a pause is not a failure' do
      engine.wake_due(t0 + 6)
      engine.advance(parked.id)

      refute_includes flow.calls, :undo_settle
    end
  end

  describe '#expire' do
    it 'does not compensate a pause that is over (only the waits for an event run out)' do
      run = engine.start('pause', { 'seconds' => 5 })

      assert_empty engine.expire(t0 + 600)
      assert_equal WorkflowRun::WAITING, run.reload.status
    end
  end
end
