# frozen_string_literal: true

# a volume that is read only (`/etc/app:/etc/app:ro`): before it had a field of its own the `:ro` was part of the path
class VolumeReadOnly < ActiveRecord::Migration[5.1]
  def up
    add_column :volumes, :read_only, :boolean, default: false, null: false
    execute "UPDATE volumes SET read_only = 1, path = substr(path, 1, length(path) - 3) WHERE path LIKE '%:ro'"
  end

  def down
    execute "UPDATE volumes SET path = path || ':ro' WHERE read_only = 1"
    remove_column :volumes, :read_only
  end
end
