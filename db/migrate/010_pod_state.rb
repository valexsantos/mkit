# frozen_string_literal: true

# live / ready are always part of the pod state (probes are optional, see plans/rollout-deploy-strategy.md)
class PodState < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :live, :boolean, default: false, null: false
    add_column :pods, :ready, :boolean, default: false, null: false
    add_column :pods, :restart_count, :integer, default: 0, null: false
    add_column :pods, :started_at, :datetime
    add_column :pods, :last_exit_code, :integer
    add_column :pods, :created_at, :datetime
  end

  def down
    remove_column :pods, :live
    remove_column :pods, :ready
    remove_column :pods, :restart_count
    remove_column :pods, :started_at
    remove_column :pods, :last_exit_code
    remove_column :pods, :created_at
  end
end
