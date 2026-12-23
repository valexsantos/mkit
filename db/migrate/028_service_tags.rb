# frozen_string_literal: true

# The tags of a service (`tags: [load-test]` in its definition, `mkit tag`): a list, saved as JSON
class ServiceTags < ActiveRecord::Migration[5.1]
  def up
    add_column :services, :tags, :text, default: '[]', null: false
  end

  def down
    remove_column :services, :tags
  end
end
