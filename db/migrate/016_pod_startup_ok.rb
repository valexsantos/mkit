# frozen_string_literal: true

# Outcome of the startup probe on the current run of the pod: true until a startup probe says otherwise (the pods
# that already run are started). Kept in the database so a daemon restart does not probe a healthy pod again.
class PodStartupOk < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :startup_ok, :boolean, default: true, null: false
  end

  def down
    remove_column :pods, :startup_ok
  end
end
