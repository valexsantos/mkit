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

  describe MKIt::Database::BusyHandler do
    let(:now) { [0.0] }
    let(:handler) { described_class.new(1000, clock: -> { now[0] }, pause: 0) }

    it 'asks to try again until the timeout has passed' do
      assert handler.call(0)
      now[0] = 0.999
      assert handler.call(1)
    end

    it 'gives up when the timeout has passed' do
      handler.call(0)
      now[0] = 1.0

      refute handler.call(7)
    end

    it 'counts the timeout again for the next statement that finds the database busy' do
      handler.call(0)
      now[0] = 5.0

      assert handler.call(0)
    end
  end

  # The wait must not hold the Ruby VM lock: the native busy_timeout of the sqlite3 gem sleeps in C with it, so the
  # thread that holds the write lock cannot run (and commit) until the one that waits gives up.
  describe 'a sqlite connection that finds the database busy' do
    let(:dir) { Dir.mktmpdir('mkit-busy') }

    before do
      require 'active_record'
      config = described_class.connection_config('adapter' => 'sqlite3', 'database' => File.join(dir, 'db.sqlite3'),
                                                 'pool' => 5)
      ActiveRecord::Base.establish_connection(config)
      ActiveRecord::Base.connection.execute('PRAGMA journal_mode=wal')
      ActiveRecord::Base.connection.execute('CREATE TABLE things (name varchar)')
    end

    after do
      ActiveRecord::Base.remove_connection
      FileUtils.rm_rf(dir)
    end

    def in_thread(&block)
      Thread.new do
        Thread.current.report_on_exception = false
        ActiveRecord::Base.connection_pool.with_connection(&block)
      end
    end

    it 'waits for the writer, which keeps running and commits: the write goes through' do
      holding = Queue.new
      holder = in_thread do
        ActiveRecord::Base.transaction do
          ActiveRecord::Base.connection.execute("INSERT INTO things VALUES ('holder')")
          holding << true
          sleep 0.3 # work of the holder, in Ruby, while it holds the write lock
        end
      end
      holding.pop
      started = Time.now

      waiter = in_thread { ActiveRecord::Base.connection.execute("INSERT INTO things VALUES ('waiter')") }
      [holder, waiter].each(&:join)

      assert_operator Time.now - started, :<, 2, 'the waiter waited for the whole timeout instead of for the holder'
      names = ActiveRecord::Base.connection.select_values('SELECT name FROM things ORDER BY rowid')
      assert_equal %w[holder waiter], names
    end

    it 'gives up with "database is locked" after the timeout when the writer does not finish' do
      ActiveRecord::Base.establish_connection(
        described_class.connection_config('adapter' => 'sqlite3', 'database' => File.join(dir, 'db.sqlite3'),
                                          'pool' => 5, 'timeout' => 300)
      )
      holding = Queue.new
      release = Queue.new
      holder = in_thread do
        ActiveRecord::Base.transaction do
          ActiveRecord::Base.connection.execute("INSERT INTO things VALUES ('holder')")
          holding << true
          release.pop
        end
      end
      holding.pop
      started = Time.now

      error = assert_raises(ActiveRecord::StatementInvalid) do
        in_thread { ActiveRecord::Base.connection.execute("INSERT INTO things VALUES ('waiter')") }.value
      end
      release << true
      holder.join

      assert_match(/locked/, error.message)
      assert_in_delta 0.3, Time.now - started, 0.25
    end
  end
end
