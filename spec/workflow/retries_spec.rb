# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/workflow_run'
require 'mkit/workflow/definition'
require 'mkit/workflow/engine'
require_relative '../../db/migrate/013_create_workflow_runs'
require_relative '../../db/migrate/014_workflow_run_attempts'

CreateWorkflowRuns.new.up
WorkflowRunAttempts.new.up
WorkflowRun.reset_column_information
class MkitJob; end unless defined?(MkitJob)

# 'flaky' fails as many times as the context says, then works
class RetryFlow < MKIt::Workflow::Definition
  workflow_name 'retry'
  attr_reader :calls

  def initialize
    super
    @calls = []
    @tries = 0
  end

  step :first, compensate: :undo_first do |_ctx|
    @calls << :first
  end

  step :flaky, retries: 2, backoff: 10 do |ctx|
    @calls << :flaky
    @tries += 1
    raise "attempt #{@tries} failed" if @tries <= ctx['fail_times'].to_i
  end

  step :last do |ctx|
    @calls << :last
    raise 'last failed' if ctx['fail_last']
  end

  def undo_first(_ctx)
    @calls << :undo_first
  end
end

describe 'workflow step retries' do
  let(:t0) { Time.utc(2026, 11, 29, 10, 0, 0) }
  let(:clock) { [t0] }
  let(:flow) { RetryFlow.new }
  let(:section) { {} }
  let(:settings) { MKIt::Workflow.settings(section) }
  let(:engine) { MKIt::Workflow::Engine.new(definitions: [flow], clock: -> { clock[0] }, settings: settings) }

  before do
    WorkflowRun.delete_all
    MkitJob.stubs(:publish)
  end

  it 'schedules a retry of a failing step instead of compensating' do
    run = engine.start('retry', { 'fail_times' => 1 }).reload
    assert_equal WorkflowRun::RETRYING, run.status
    assert_equal 1, run.attempts
    assert_equal t0 + 10, run.wait_until
    assert_equal 'attempt 1 failed', run.error
    assert_equal %i[first flaky], flow.calls
  end

  it 'does not retry before the backoff has elapsed' do
    engine.start('retry', { 'fail_times' => 1 })
    clock[0] = t0 + 9
    MkitJob.expects(:publish).never
    assert_empty engine.retry_due
  end

  it 'queues the retry once the backoff has elapsed, and the workflow then goes on' do
    run = engine.start('retry', { 'fail_times' => 1 })
    clock[0] = t0 + 10
    MkitJob.expects(:publish).with(topic: :workflow_run, service_id: run.service_id, data: { 'workflow_id' => run.id })
    assert_equal 1, engine.retry_due.size
    engine.advance(run.id)
    assert_equal WorkflowRun::COMPLETED, run.reload.status
    assert_equal %i[first flaky flaky last], flow.calls
  end

  it 'doubles the backoff on each attempt' do
    run = engine.start('retry', { 'fail_times' => 2 })
    clock[0] = t0 + 10
    engine.retry_due
    engine.advance(run.id)
    assert_equal 2, run.reload.attempts
    assert_equal clock[0] + 20, run.wait_until
  end

  it 'starts counting again for the next step' do
    run = engine.start('retry', { 'fail_times' => 1 })
    clock[0] = t0 + 10
    engine.retry_due
    engine.advance(run.id)
    assert_equal 0, run.reload.attempts
  end

  it 'compensates when the retries are used up' do
    run = engine.start('retry', { 'fail_times' => 3 })
    2.times do
      clock[0] += 60
      engine.retry_due
      engine.advance(run.id)
    end
    assert_equal WorkflowRun::COMPENSATED, run.reload.status
    assert_equal 'attempt 3 failed', run.error
    assert_equal %i[first flaky flaky flaky undo_first], flow.calls
  end

  it 'tells the definition only when the retries are used up' do
    flow.expects(:failed).once
    run = engine.start('retry', { 'fail_times' => 3 })
    2.times do
      clock[0] += 60
      engine.retry_due
      engine.advance(run.id)
    end
  end

  it 'is not picked up as unfinished: only the timer wakes it' do
    engine.start('retry', { 'fail_times' => 1 })
    MkitJob.expects(:publish).never
    engine.resume_all
  end

  describe 'the configuration (mkit.workflow)' do
    describe 'a step that declares nothing' do
      it 'is not retried by default: it compensates at once' do
        run = engine.start('retry', { 'fail_last' => true })
        assert_equal WorkflowRun::COMPENSATED, run.reload.status
      end

      describe 'with defaults' do
        let(:section) { { 'defaults' => { 'retries' => 1, 'backoff' => 3 } } }

        it 'takes the default retries and backoff' do
          run = engine.start('retry', { 'fail_last' => true }).reload
          assert_equal WorkflowRun::RETRYING, run.status
          assert_equal t0 + 3, run.wait_until
        end

        it 'keeps what the step declares over the defaults' do
          run = engine.start('retry', { 'fail_times' => 1 }).reload
          assert_equal t0 + 10, run.wait_until
        end
      end
    end

    describe 'an entry of the step' do
      let(:section) do
        { 'defaults' => { 'retries' => 1 },
          'steps' => { 'retry' => { 'flaky' => { 'retries' => 0 }, 'last' => { 'retries' => 1, 'backoff' => 7 } } } }
      end

      it 'wins over what the step declares' do
        run = engine.start('retry', { 'fail_times' => 1 })
        assert_equal WorkflowRun::COMPENSATED, run.reload.status
      end

      it 'wins over the defaults, key by key' do
        run = engine.start('retry', { 'fail_last' => true }).reload
        assert_equal WorkflowRun::RETRYING, run.status
        assert_equal t0 + 7, run.wait_until
      end
    end
  end
end
