# frozen_string_literal: true

require 'spec_helper'
require 'mkit/database'

# The job manager writes from several threads, each with its own connection: a write that finds the database busy
# must wait for the other (busy_timeout), not fail at once with "database is locked".
describe MKIt::Database do
  describe '.ensure_directory' do
    let(:root) { Dir.mktmpdir('mkit-db') }

    after { FileUtils.rm_rf(root) }

    it 'creates the directory of a sqlite file' do
      described_class.ensure_directory('adapter' => 'sqlite3', 'database' => "#{root}/var/lib/mkit/x.sqlite")

      assert File.directory?("#{root}/var/lib/mkit")
    end

    it 'is fine when the directory is already there' do
      described_class.ensure_directory('adapter' => 'sqlite3', 'database' => "#{root}/x.sqlite")

      assert File.directory?(root)
    end

    it 'leaves an in-memory database and another adapter alone' do
      described_class.ensure_directory('adapter' => 'sqlite3', 'database' => ':memory:')
      described_class.ensure_directory('adapter' => 'postgresql', 'database' => "#{root}/never/mkit")

      refute File.exist?("#{root}/never")
    end
  end

  describe '.connection_config' do
    it 'makes a sqlite connection wait 5 s for a busy database' do
      config = described_class.connection_config('adapter' => 'sqlite3', 'database' => '/tmp/x.sqlite', 'pool' => 1024)

      assert_equal 5000, config['timeout']
      assert_equal 1024, config['pool']
    end

    it 'lets the configuration file say how long' do
      config = described_class.connection_config('adapter' => 'sqlite3', 'database' => 'x', 'timeout' => 30_000)

      assert_equal 30_000, config['timeout']
    end

    it 'does not touch the connection of another database' do
      config = described_class.connection_config('adapter' => 'postgresql', 'database' => 'mkit')

      refute config.key?('timeout')
    end

    it 'takes the keys as strings or symbols' do
      assert_equal 5000, described_class.connection_config(adapter: 'sqlite3', database: 'x')['timeout']
    end

    it 'does not change the hash it was given' do
      given = { 'adapter' => 'sqlite3', 'database' => 'x' }
      described_class.connection_config(given)

      refute given.key?('timeout')
    end
  end

  it 'is what the connection of a sqlite file really uses: the connection waits for the other writer' do
    require 'active_record'
    require 'tmpdir'
    dir = Dir.mktmpdir('mkit-busy')
    config = described_class.connection_config('adapter' => 'sqlite3', 'database' => File.join(dir, 'db.sqlite3'))
    ActiveRecord::Base.establish_connection(config)

    assert_equal 5000, ActiveRecord::Base.connection.select_value('PRAGMA busy_timeout').to_i
  ensure
    ActiveRecord::Base.remove_connection
    FileUtils.rm_rf(dir)
  end
end
