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

# steps record what they did; 'fail_at' makes a step raise, 'fail_undo' makes a compensation raise
class TestFlow < MKIt::Workflow::Definition
  workflow_name 'test'
  attr_reader :calls

  def initialize
    super
    @calls = []
  end

  step :a, compensate: :undo_a do |ctx|
    @calls << :a
    ctx['a'] = 1
  end

  step :b, compensate: :undo_b do |ctx|
    @calls << :b
    raise 'b failed' if ctx['fail_at'] == 'b'

    wait_for(:thing_done, ctx['key'], timeout: 60) if ctx['wait']
  end

  step :c do |ctx|
    @calls << :c
    raise 'c failed' if ctx['fail_at'] == 'c'
  end

  def undo_a(_ctx)
    @calls << :undo_a
    raise 'cannot undo a' if _ctx['fail_undo']
  end

  def undo_b(_ctx)
    @calls << :undo_b
  end
end

describe MKIt::Workflow::Engine do
  let(:t0) { Time.utc(2026, 11, 25, 10, 0, 0) }
  let(:flow) { TestFlow.new }
  let(:engine) { described_class.new(definitions: [flow], clock: -> { t0 }) }

  before do
    WorkflowRun.delete_all
    MkitJob.stubs(:publish)
  end

  describe '#start' do
    it 'runs every step in order and completes' do
      run = engine.start('test', { 'key' => 'k' })
      assert_equal %i[a b c], flow.calls
      assert_equal WorkflowRun::COMPLETED, run.reload.status
      assert_equal 3, run.step_index
    end

    it 'keeps what the steps put in the context' do
      run = engine.start('test')
      assert_equal 1, run.reload.context['a']
    end

    it 'rejects an unknown workflow' do
      assert_raises(KeyError) { engine.start('nope') }
    end

    it 'remembers the service' do
      assert_equal 7, engine.start('test', {}, service_id: 7).service_id
    end
  end

  describe 'a failing step' do
    it 'compensates the steps already done, newest first, and keeps the error' do
      run = engine.start('test', { 'fail_at' => 'c' })
      assert_equal %i[a b c undo_b undo_a], flow.calls
      assert_equal WorkflowRun::COMPENSATED, run.reload.status
      assert_equal 'c failed', run.error
    end

    it 'tells the definition when a step fails for good, before compensating' do
      flow.expects(:failed).with(has_entry('fail_at', 'c'), responds_with(:message, 'c failed'))
      engine.start('test', { 'fail_at' => 'c' })
    end

    it 'compensates even when the failure hook raises' do
      flow.stubs(:failed).raises('hook broke')
      run = engine.start('test', { 'fail_at' => 'c' })
      assert_equal %i[a b c undo_b undo_a], flow.calls
      assert_equal WorkflowRun::COMPENSATED, run.reload.status
    end

    it 'does not compensate the step that failed' do
      engine.start('test', { 'fail_at' => 'b' })
      assert_equal %i[a b undo_a], flow.calls
    end

    it 'keeps going when a compensation fails and ends FAILED' do
      run = engine.start('test', { 'fail_at' => 'c', 'fail_undo' => true })
      assert_equal %i[a b c undo_b undo_a], flow.calls
      assert_equal WorkflowRun::FAILED, run.reload.status
    end
  end

  describe 'waiting' do
    let(:parked) { engine.start('test', { 'wait' => true, 'key' => 'k1' }) }

    it 'parks the workflow until the event arrives' do
      assert_equal WorkflowRun::WAITING, parked.reload.status
      assert_equal 'thing_done:k1', parked.waiting_for
      assert_equal t0 + 60, parked.wait_until
      assert_equal %i[a b], flow.calls
    end

    it 'resumes with the next step when the event arrives' do
      parked
      assert_equal 1, engine.signal(:thing_done, 'k1')
      assert_equal %i[a b c], flow.calls
      assert_equal WorkflowRun::COMPLETED, parked.reload.status
      assert_nil parked.waiting_for
    end

    it 'ignores events nobody waits for' do
      parked
      assert_equal 0, engine.signal(:thing_done, 'other')
      assert_equal 0, engine.signal(:other_thing, 'k1')
      assert_equal WorkflowRun::WAITING, parked.reload.status
    end

    it 'does not wait for the same event twice' do
      parked
      engine.signal(:thing_done, 'k1')
      assert_equal 0, engine.signal(:thing_done, 'k1')
    end

    describe '#expire' do
      it 'flags the workflows that waited too long and queues them to be compensated' do
        parked
        MkitJob.expects(:publish).with(topic: :workflow_run, service_id: parked.service_id, data: { 'workflow_id' => parked.id })
        assert_equal [parked.id], engine.expire(t0 + 61).map(&:id)
        parked.reload
        assert_equal WorkflowRun::COMPENSATING, parked.status
        assert_equal 'timed out waiting for thing_done:k1', parked.error
      end

      it 'leaves alone the ones still within their time' do
        parked
        assert_empty engine.expire(t0 + 59)
        assert_equal WorkflowRun::WAITING, parked.reload.status
      end

      it 'compensates the waiting step too, as it already ran' do
        parked
        engine.expire(t0 + 61)
        engine.advance(parked.id)
        assert_equal %i[a b undo_b undo_a], flow.calls
        assert_equal WorkflowRun::COMPENSATED, parked.reload.status
      end
    end
  end

  describe 'after a crash' do
    it '#advance continues a running workflow where it stopped' do
      run = WorkflowRun.create!(name: 'test', status: WorkflowRun::RUNNING, step_index: 2, context: {})
      engine.advance(run.id)
      assert_equal [:c], flow.calls
      assert_equal WorkflowRun::COMPLETED, run.reload.status
    end

    it '#advance continues a compensation where it stopped' do
      run = WorkflowRun.create!(name: 'test', status: WorkflowRun::COMPENSATING, step_index: 0, context: {})
      engine.advance(run.id)
      assert_equal [:undo_a], flow.calls
      assert_equal WorkflowRun::COMPENSATED, run.reload.status
    end

    it '#advance does nothing for a workflow that is over or waiting' do
      done = WorkflowRun.create!(name: 'test', status: WorkflowRun::COMPLETED, step_index: 3, context: {})
      waiting = WorkflowRun.create!(name: 'test', status: WorkflowRun::WAITING, step_index: 1, context: {},
                                    waiting_for: 'x:y', wait_until: t0 + 5)
      engine.advance(done.id)
      engine.advance(waiting.id)
      assert_empty flow.calls
    end

    it '#resume_all queues the unfinished workflows' do
      running = WorkflowRun.create!(name: 'test', status: WorkflowRun::RUNNING, step_index: 1, context: {})
      comp = WorkflowRun.create!(name: 'test', status: WorkflowRun::COMPENSATING, step_index: 0, context: {})
      WorkflowRun.create!(name: 'test', status: WorkflowRun::WAITING, step_index: 1, context: {})
      WorkflowRun.create!(name: 'test', status: WorkflowRun::COMPLETED, step_index: 3, context: {})
      queued = []
      MkitJob.stubs(:publish).with { |args| queued << args[:data]['workflow_id'] }
      engine.resume_all
      assert_equal [running.id, comp.id].sort, queued.sort
    end
  end

  describe 'when the runtime goes away' do
    let(:down) { MKIt::Container::RuntimeDown.new('cannot reach socket') }

    it 'does not retry, fail nor compensate: it leaves the workflow where it is for the job to come back' do
      flow.define_singleton_method(:run_step) { |step, ctx| step.name == :b ? raise(MKIt::Container::RuntimeDown, 'gone') : super(step, ctx) }
      run = WorkflowRun.create!(name: 'test', status: WorkflowRun::RUNNING, context: {})

      assert_raises(MKIt::Container::RuntimeDown) { engine.advance(run.id) }
      run.reload
      assert_equal WorkflowRun::RUNNING, run.status
      assert_equal 1, run.step_index
      assert_equal 0, run.attempts
      assert_equal [:a], flow.calls
    end

    it 'does not take a compensation that could not run for one that failed' do
      flow.define_singleton_method(:undo_step) { |_step, _ctx| raise MKIt::Container::RuntimeDown, 'gone' }
      run = WorkflowRun.create!(name: 'test', status: WorkflowRun::COMPENSATING, step_index: 0, context: {})

      assert_raises(MKIt::Container::RuntimeDown) { engine.advance(run.id) }
      run.reload
      assert_equal WorkflowRun::COMPENSATING, run.status
      refute run.compensation_failed
    end
  end
end
