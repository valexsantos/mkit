# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require_relative '../../db/migrate/027_volume_read_only'

# a volume written with :ro before it had a field of its own kept it in the path
describe VolumeReadOnly do
  def rows = ActiveRecord::Base.connection.select_rows('SELECT name, path, read_only FROM volumes ORDER BY id')

  before do
    ActiveRecord::Schema.define do
      create_table :volumes, force: true do |t|
        t.string :name
        t.string :path
      end
    end
    ActiveRecord::Base.connection.execute("INSERT INTO volumes (name, path) VALUES ('/etc/app', '/etc/app:ro'), ('data', '/data')")
  end

  it 'takes the :ro out of the path and into the field, and leaves the others as they are' do
    described_class.new.up

    assert_equal [['/etc/app', '/etc/app', 1], ['data', '/data', 0]], rows
  end

  it 'puts the :ro back in the path' do
    described_class.new.up
    described_class.new.down

    assert_equal [['/etc/app', '/etc/app:ro'], ['data', '/data']], ActiveRecord::Base.connection.select_rows('SELECT name, path FROM volumes ORDER BY id')
  end
end
