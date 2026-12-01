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

# a: done and undone; b: waits for an event, or gives up when the context says so; c: the rest
class CancelFlow < MKIt::Workflow::Definition
  workflow_name 'cancellable'
  attr_reader :calls, :failures

  def initialize
    super
    @calls = []
    @failures = []
  end

  step :a, compensate: :undo_a do |_ctx|
    @calls << :a
  end

  step :b, compensate: :undo_b, retries: 3, backoff: 1 do |ctx|
    @calls << :b
    raise MKIt::Workflow::Cancel, 'the service is stopped' if ctx['give_up']

    next wait_for(:thing_done, 'k', timeout: 60) if ctx['wait']

    pause(30) if ctx['pause']
  end

  step :c do |_ctx|
    @calls << :c
  end

  def undo_a(_ctx)
    @calls << :undo_a
  end

  def undo_b(_ctx)
    @calls << :undo_b
  end

  def failed(_context, error)
    @failures << error.message
  end
end

describe MKIt::Workflow::Engine do
  let(:t0) { Time.utc(2026, 12, 1, 10, 0, 0) }
  let(:flow) { CancelFlow.new }
  let(:engine) { described_class.new(definitions: [flow], clock: -> { t0 }) }

  before do
    WorkflowRun.delete_all
    MkitJob.stubs(:publish)
  end

  describe 'a step that gives up (Cancel)' do
    it 'undoes what was done and does not try again, whatever the retries' do
      run = engine.start('cancellable', { 'give_up' => true }).reload

      assert_equal WorkflowRun::COMPENSATED, run.status
      assert_equal %i[a b undo_a], flow.calls
      assert_match(/cancelled: the service is stopped/, run.error)
    end

    it 'is not a failure: the failure hook is not called' do
      engine.start('cancellable', { 'give_up' => true })

      assert_empty flow.failures
    end
  end

  describe '#cancel' do
    def parked(service_id: 5, **context)
      engine.start('cancellable', context, service_id: service_id)
    end

    it 'sends the workflows of the service that are waiting to be undone, the step that waits included' do
      run = parked('wait' => true)
      MkitJob.expects(:publish).with(topic: :workflow_run, service_id: 5, data: { 'workflow_id' => run.id })

      assert_equal [run.id], engine.cancel('cancellable', service_id: 5).map(&:id)
      engine.advance(run.id)

      assert_equal WorkflowRun::COMPENSATED, run.reload.status
      assert_equal %i[a b undo_b undo_a], flow.calls
      assert_equal 'cancelled', run.error
    end

    it 'also stops a pause' do
      run = parked('pause' => true)
      engine.cancel('cancellable', service_id: 5)
      engine.advance(run.id)

      assert_equal WorkflowRun::COMPENSATED, run.reload.status
    end

    it 'leaves the ones of other services' do
      run = parked(service_id: 6, 'wait' => true)

      assert_empty engine.cancel('cancellable', service_id: 5)
      assert_equal WorkflowRun::WAITING, run.reload.status
    end

    it 'leaves the ones of other workflows' do
      run = parked('wait' => true)

      assert_empty engine.cancel('other', service_id: 5)
      assert_equal WorkflowRun::WAITING, run.reload.status
    end

    it 'leaves the finished ones' do
      parked

      assert_empty engine.cancel('cancellable', service_id: 5)
    end
  end
end
