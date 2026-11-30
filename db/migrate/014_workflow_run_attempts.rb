# frozen_string_literal: true

# how many times the current step of a workflow run was retried (steps declared with `retries:`)
class WorkflowRunAttempts < ActiveRecord::Migration[5.1]
  def up
    add_column :workflow_runs, :attempts, :integer, null: false, default: 0
  end

  def down
    remove_column :workflow_runs, :attempts
  end
end
