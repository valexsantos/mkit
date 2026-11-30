# frozen_string_literal: true

# Why the container of the pod could not be created (nil once it ran): a pod that never ran and has it is FAILED.
class PodCreationError < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :creation_error, :text
  end

  def down
    remove_column :pods, :creation_error
  end
end
