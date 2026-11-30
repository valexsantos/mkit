# frozen_string_literal: true

# outcome of the probes on the pod: a pod is live while liveness_ok, ready while also readiness_ok
class PodProbeState < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :liveness_ok, :boolean, default: true, null: false
    add_column :pods, :readiness_ok, :boolean, default: true, null: false
    add_column :pods, :last_probe_at, :datetime
    add_column :pods, :last_probe_error, :string
  end

  def down
    remove_column :pods, :liveness_ok
    remove_column :pods, :readiness_ok
    remove_column :pods, :last_probe_at
    remove_column :pods, :last_probe_error
  end
end
