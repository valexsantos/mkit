# frozen_string_literal: true

# durable state of the workflows (MKIt::Workflow::Engine): where each one is, what it waits for
class CreateWorkflowRuns < ActiveRecord::Migration[5.1]
  def up
    create_table :workflow_runs do |t|
      t.string :name, null: false
      t.string :status, null: false
      t.integer :step_index, null: false, default: 0
      t.text :payload # context, json
      t.string :waiting_for # event:key
      t.datetime :wait_until
      t.string :error
      t.boolean :compensation_failed, null: false, default: false
      t.integer :service_id
      t.timestamp :created_at
      t.timestamp :updated_at
    end
    add_index :workflow_runs, :status
  end

  def down
    drop_table :workflow_runs
  end
end
