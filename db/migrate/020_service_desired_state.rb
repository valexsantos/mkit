# frozen_string_literal: true

# What the service should be doing (running | stopped): a rollout does not touch a service that is stopped, and
# `start` takes it up again. A new service runs.
class ServiceDesiredState < ActiveRecord::Migration[5.1]
  def up
    add_column :services, :desired_state, :string, default: 'running', null: false
    # the services whose pods are all stopped were stopped on purpose
    execute <<~SQL
      UPDATE services SET desired_state = 'stopped'
      WHERE NOT EXISTS (SELECT 1 FROM pods WHERE pods.service_id = services.id AND pods.desired_state = 'running')
    SQL
  end

  def down
    remove_column :services, :desired_state
  end
end
