# frozen_string_literal: true

# What the pod should be doing (running | stopped), so the supervisor can start the ones that died, and
# the crash bookkeeping of its backoff: crashes in a row and when the next restart is due
# (see plans/restart-supervisor.md).
class PodDesiredState < ActiveRecord::Migration[5.1]
  def up
    add_column :pods, :desired_state, :string, default: 'stopped', null: false
    add_column :pods, :crash_count, :integer, default: 0, null: false
    add_column :pods, :next_restart_at, :datetime
    # conservative: only the pods that run now are wanted running; a stopped one may have been stopped on purpose
    execute "UPDATE pods SET desired_state = 'running' WHERE live = #{quoted_true}"
  end

  def down
    remove_column :pods, :desired_state
    remove_column :pods, :crash_count
    remove_column :pods, :next_restart_at
  end

  private

  def quoted_true
    connection.quoted_true
  end
end
