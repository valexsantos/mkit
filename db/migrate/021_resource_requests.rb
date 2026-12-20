# frozen_string_literal: true

# What a service asks for (`resources.requests`: cpu and memory), next to what it may not pass (`limits`).
class ResourceRequests < ActiveRecord::Migration[5.1]
  def change
    add_column :resources, :cpu_requests, :string
    add_column :resources, :memory_requests, :string
  end
end
