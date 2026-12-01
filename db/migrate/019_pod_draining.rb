# frozen_string_literal: true

# A pod that stopped being sent traffic while it finishes what it already had, before it is stopped.
class PodDraining < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :draining, :boolean, default: false, null: false
  end

  def down
    remove_column :pods, :draining
  end
end
