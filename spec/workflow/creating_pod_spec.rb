# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'mkit/app/model/workflow_run'
require_relative '../../db/migrate/013_create_workflow_runs'

CreateWorkflowRuns.new.up

describe WorkflowRun, '.creating_pod?' do
  before { described_class.delete_all }

  def a_run(name, status, pod_name = 'web')
    described_class.create!(name: name, status: status, context: { 'pod_name' => pod_name })
  end

  it 'is true while the container of the pod is being created or retried' do
    a_run('create_pod', described_class::RUNNING)
    assert described_class.creating_pod?('web')
    described_class.delete_all
    a_run('replace_pod', described_class::RETRYING)
    assert described_class.creating_pod?('web')
  end

  it 'is false once the container exists (waiting, finished) or for another pod' do
    a_run('replace_pod', described_class::WAITING)
    a_run('create_pod', described_class::COMPLETED)
    a_run('create_pod', described_class::RUNNING, 'other')
    a_run('destroy_pod', described_class::RUNNING)
    refute described_class.creating_pod?('web')
  end
end
