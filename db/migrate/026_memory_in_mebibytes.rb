# frozen_string_literal: true

# the memory of a definition is `256Mi` or `1Gi`: `256m` was MiB and is written `256Mi` now (an `m` is a milli)
class MemoryInMebibytes < ActiveRecord::Migration[5.1]
  COLUMNS = %i[memory_limits memory_requests].freeze

  def up
    COLUMNS.each do |column|
      execute "UPDATE resources SET #{column} = substr(#{column}, 1, length(#{column}) - 1) || 'Mi' WHERE #{column} GLOB '[0-9]*m'"
    end
  end

  def down
    COLUMNS.each do |column|
      execute "UPDATE resources SET #{column} = substr(#{column}, 1, length(#{column}) - 2) || 'm' WHERE #{column} GLOB '[0-9]*Mi'"
    end
  end
end
