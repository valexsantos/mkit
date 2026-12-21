# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require_relative '../../db/migrate/026_memory_in_mebibytes'

ActiveRecord::Schema.define do
  create_table :resources, force: true do |t|
    t.string :memory_limits
    t.string :memory_requests
    t.string :cpu_limits
  end
end

# a memory written `512m` (MiB) in a stored service is `512Mi` after the migration; nothing else changes
describe MemoryInMebibytes do
  def rows = ActiveRecord::Base.connection.select_rows('SELECT memory_limits, memory_requests, cpu_limits FROM resources ORDER BY id')

  before do
    ActiveRecord::Base.connection.execute('DELETE FROM resources')
    ActiveRecord::Base.connection.execute(
      "INSERT INTO resources (memory_limits, memory_requests, cpu_limits) VALUES ('512m', '256m', '250m'), ('1Gi', '256Mi', NULL), (NULL, NULL, NULL)"
    )
  end

  it 'writes the m of a memory as Mi, and leaves the cpu, the Mi, the Gi and the empty ones' do
    described_class.new.up

    assert_equal [%w[512Mi 256Mi 250m], ['1Gi', '256Mi', nil], [nil, nil, nil]], rows
  end

  it 'goes back to the m' do
    described_class.new.up
    described_class.new.down

    assert_equal [%w[512m 256m 250m], ['1Gi', '256m', nil], [nil, nil, nil]], rows
  end
end
