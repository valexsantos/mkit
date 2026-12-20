# frozen_string_literal: true

# The `autoscale` block of a service: the CPU target (% of what each pod requested) and the two stabilization windows.
# Without a target the service is not autoscaled.
class ServiceAutoscaleConfig < ActiveRecord::Migration[5.1]
  def up
    add_column :services, :autoscale_target, :integer
    add_column :services, :autoscale_scale_up_window, :integer
    add_column :services, :autoscale_scale_down_window, :integer
  end

  def down
    remove_column :services, :autoscale_scale_down_window
    remove_column :services, :autoscale_scale_up_window
    remove_column :services, :autoscale_target
  end
end
