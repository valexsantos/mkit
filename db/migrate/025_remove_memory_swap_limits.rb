# frozen_string_literal: true

# limits.memory is the total memory of a pod (memory and swap together): there is no swap limit of its own
class RemoveMemorySwapLimits < ActiveRecord::Migration[5.1]
  def up
    remove_column :resources, :memory_swap_limits
  end

  def down
    add_column :resources, :memory_swap_limits, :string
  end
end
