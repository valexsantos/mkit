# frozen_string_literal: true

# How a pod leaves (see MKIt::Termination): what a service sets for itself (nil: the configured value), and the pod
# that stopped being sent traffic while it finishes what it already had.
class Termination < ActiveRecord::Migration[5.1]
  def up
    add_column :services, :drain_seconds, :integer
    add_column :services, :termination_grace_seconds, :integer
    add_column :pods, :draining, :boolean, default: false, null: false
  end

  def down
    remove_column :services, :drain_seconds
    remove_column :services, :termination_grace_seconds
    remove_column :pods, :draining
  end
end
