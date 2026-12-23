# frozen_string_literal: true

# Why a pod restarts. The pod keeps the reason of the container that ended (exit_reason) until the next start; the
# service counts them (restart_reasons, a JSON map reason => times), so the numbers outlive the pods a rollout replaces.
class RestartReasons < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :exit_reason, :string
    add_column :services, :restart_reasons, :text, default: '{}', null: false
  end

  def down
    remove_column :services, :restart_reasons
    remove_column :pods, :exit_reason
  end
end
