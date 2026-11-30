# frozen_string_literal: true

# optional liveness / readiness probes of a service
class CreateProbes < ActiveRecord::Migration[5.1]
  def up
    create_table :probes do |t|
      t.integer :service_id
      t.string :kind, null: false # liveness|readiness
      t.string :probe_type, null: false # http|cmd
      t.string :path
      t.integer :port
      t.string :command
      t.integer :interval, null: false, default: 10
      t.integer :timeout, null: false, default: 2
      t.integer :failure_threshold, null: false, default: 3
      t.integer :success_threshold, null: false, default: 1
      t.integer :initial_delay, null: false, default: 0
      t.timestamp :created_at
      t.timestamp :updated_at
    end
  end

  def down
    drop_table :probes
  end
end
