# frozen_string_literal: true

# What a service sets for how its pods leave (see MKIt::Termination); nil: the value of mkit_config.yml applies.
class ServiceTermination < ActiveRecord::Migration[5.1]
  def up
    add_column :services, :drain_seconds, :integer
    add_column :services, :termination_grace_seconds, :integer
  end

  def down
    remove_column :services, :drain_seconds
    remove_column :services, :termination_grace_seconds
  end
end
