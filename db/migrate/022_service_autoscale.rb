# frozen_string_literal: true

# The pods a service keeps (`desired_replicas`, the min when none) apart from the bounds an autoscaler moves them in
# (`min_replicas`, `max_replicas`); whether the autoscaler is on; and when it last changed the number.
class ServiceAutoscale < ActiveRecord::Migration[5.1]
  def up
    add_column :services, :desired_replicas, :integer
    add_column :services, :hpa_enabled, :boolean, default: false, null: false
    add_column :services, :last_scaled_at, :datetime
  end

  def down
    remove_column :services, :last_scaled_at
    remove_column :services, :hpa_enabled
    remove_column :services, :desired_replicas
  end
end
