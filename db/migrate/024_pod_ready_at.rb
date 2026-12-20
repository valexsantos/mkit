# frozen_string_literal: true

# Since when a pod is ready (nil while it is not): what the autoscaler waits on before it counts the CPU of a new pod.
class PodReadyAt < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :ready_at, :datetime
  end

  def down
    remove_column :pods, :ready_at
  end
end
