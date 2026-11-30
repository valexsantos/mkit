# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/workflow_run'
require 'mkit/workflow/janitor'
require_relative '../../db/migrate/013_create_workflow_runs'

CreateWorkflowRuns.new.up

describe MKIt::Workflow::Janitor do
  let(:now) { Time.utc(2026, 11, 29, 12) }
  let(:retention) { 7 * 24 * 3600 }
  let(:janitor) { described_class.new(retention: retention, interval: 0.01, clock: -> { now }) }

  def a_run(status, age_days)
    WorkflowRun.create!(name: 'test', status: status, context: {}, updated_at: now - (age_days * 24 * 3600))
  end

  before { WorkflowRun.delete_all }

  describe '#purge' do
    it 'removes the completed and compensated runs older than the retention' do
      old = [a_run(WorkflowRun::COMPLETED, 8), a_run(WorkflowRun::COMPENSATED, 8)]
      janitor.purge
      assert_empty WorkflowRun.where(id: old.map(&:id))
    end

    it 'keeps the finished runs still inside the retention' do
      recent = a_run(WorkflowRun::COMPLETED, 6)
      janitor.purge
      assert WorkflowRun.exists?(recent.id)
    end

    it 'keeps the failed runs, someone has to look at them' do
      failed = a_run(WorkflowRun::FAILED, 30)
      janitor.purge
      assert WorkflowRun.exists?(failed.id)
    end

    it 'never touches the runs that did not finish' do
      open = [WorkflowRun::RUNNING, WorkflowRun::WAITING, WorkflowRun::COMPENSATING].map { |status| a_run(status, 30) }
      janitor.purge
      assert_equal open.map(&:id).sort, WorkflowRun.pluck(:id).sort
    end

    it 'answers how many runs it removed' do
      2.times { a_run(WorkflowRun::COMPLETED, 9) }
      a_run(WorkflowRun::COMPLETED, 1)
      assert_equal 2, janitor.purge
    end
  end

  describe 'the periodic purge' do
    it 'purges over and over, and keeps going when it fails' do
      calls = Queue.new
      janitor.stubs(:purge).with { calls << :purge }.raises(StandardError, 'db locked')
      janitor.start
      Timeout.timeout(2) { 3.times { calls.pop } }
      janitor.stop
    end
  end
end
