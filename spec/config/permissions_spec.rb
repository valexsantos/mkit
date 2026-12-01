# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'mkit/config/permissions'

describe MKIt::Config::Permissions do
  let(:dir) { Dir.mktmpdir }

  def touch(name, mode)
    File.write("#{dir}/#{name}", 'x')
    File.chmod(mode, "#{dir}/#{name}")
    "#{dir}/#{name}"
  end

  def mode(path)
    File.stat(path).mode & 0o777
  end

  describe '.create_dir' do
    it 'makes the directory for its owner only' do
      target = "#{dir}/mkit"

      described_class.create_dir(target)

      assert_equal 0o700, mode(target)
    end
  end

  describe '.restrict' do
    it 'leaves the file to its owner' do
      file = touch('mkit_config.yml', 0o644)

      described_class.restrict(file)

      assert_equal 0o600, mode(file)
    end
  end

  describe '.open_files' do
    it 'lists the secret files that others can read' do
      touch('mkit_config.yml', 0o644)
      touch('mkit.key', 0o640)
      touch('mkit.pem', 0o600)

      assert_equal %w[mkit_config.yml mkit.key].sort, described_class.open_files(dir).map { |f| File.basename(f) }.sort
    end

    it 'does not list what is not secret, or what is not there' do
      touch('database.yml', 0o644)

      assert_empty described_class.open_files(dir)
    end
  end

  describe 'the files of the client' do
    it 'are the client id, in mkitc_config.yml' do
      touch('mkitc_config.yml', 0o644)
      touch('mkit_config.yml', 0o644) # the one of the server is not looked at here

      files = described_class.open_files(dir, described_class::CLIENT_SECRET_FILES)

      assert_equal ['mkitc_config.yml'], files.map { |f| File.basename(f) }
    end

    it 'are warned about like the ones of the server' do
      touch('mkitc_config.yml', 0o644)
      logger = mock('logger')
      logger.expects(:warn).with(all_of(includes('mkitc_config.yml'), includes('chmod 600')))

      described_class.warn_about(dir, logger, described_class::CLIENT_SECRET_FILES)
    end
  end

  describe '.warn_about' do
    it 'says which files to close, and how' do
      file = touch('mkit.key', 0o644)
      logger = mock('logger')
      logger.expects(:warn).with(all_of(includes(file), includes('chmod 600')))

      described_class.warn_about(dir, logger)
    end

    it 'says nothing when every secret is closed' do
      touch('mkit.key', 0o600)
      logger = mock('logger')
      logger.expects(:warn).never

      described_class.warn_about(dir, logger)
    end
  end
end
