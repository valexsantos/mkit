# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'mkit/app/helpers/haproxy'

# every service shares the one HAProxy: two reloads at the same time (two services changing together) must not overlap
describe MKIt::HAProxy do
  let(:dir) { Dir.mktmpdir('mkit-haproxy') }

  after { FileUtils.rm_rf(dir) }

  # `mkdir` fails when the directory is there: it says whether another command was running at the same time
  def control(name)
    command = "if mkdir #{dir}/busy 2>/dev/null; then sleep 0.3; rmdir #{dir}/busy; echo alone; else echo overlap; fi"
    MKIt::Config.stubs(:mkit).returns('haproxy' => { 'ctrl' => { name => command } })
  end

  %w[reload start stop].each do |command|
    it "runs one #{command} at a time" do
      control(command)
      answers = Array.new(3) { Thread.new { described_class.public_send(command) } }.map(&:value).map(&:strip)

      assert_equal %w[alone alone alone], answers
    end
  end

  it 'restarts (stop and start) without waiting for itself' do
    MKIt::Config.stubs(:mkit).returns('haproxy' => { 'ctrl' => { 'stop' => 'echo stopped', 'start' => 'echo started' } })
    result = Timeout.timeout(5) { described_class.restart }

    assert_equal "started\n", result
  end

  # the defaults file: the one the service configs rely on (they take the defaults `mkit-http` and `mkit-tcp` from it)
  describe '.install_defaults' do
    let(:template) { "#{dir}/template.cfg" }
    let(:target) { "#{dir}/0000_defaults.cfg" }

    before do
      MKIt::Config.stubs(:mkit).returns('haproxy' => { 'config_dir' => dir })
      File.write(template, "defaults mkit-http\ndefaults mkit-tcp\n")
    end

    it 'installs it when there is none' do
      assert_equal :installed, described_class.install_defaults(from: template)
      assert_equal File.read(template), File.read(target)
    end

    it 'keeps one that has the defaults of mkit (it may have been changed: the log, a timeout)' do
      File.write(target, "defaults mkit-http\ndefaults mkit-tcp\n# mine\n")

      assert_equal :kept, described_class.install_defaults(from: template)
      assert_match(/# mine/, File.read(target))
    end

    it 'replaces one from before the defaults of mkit, and keeps it aside where HAProxy does not read it' do
      File.write(target, "defaults\n  stats enable\n")

      assert_equal :replaced, described_class.install_defaults(from: template)
      assert_equal File.read(template), File.read(target)
      assert_equal "defaults\n  stats enable\n", File.read("#{target}.previous")
      refute_includes Dir.children(dir).select { |f| f.end_with?('.cfg') }, '0000_defaults.cfg.previous'
    end
  end

  # a service config from before the defaults of MKIt does not say `from mkit-http`: it runs on the defaults of HAProxy
  describe '.older_config?' do
    before do
      MKIt::Config.stubs(:mkit).returns('haproxy' => { 'config_dir' => dir })
      File.write("#{dir}/0010_new.cfg", "frontend web-front from mkit-http\n  bind 10.0.0.1:80\n")
      File.write("#{dir}/0011_old.cfg", "frontend web-front\n  bind 10.0.0.1:80\n")
    end

    it 'is true for a config that does not take the defaults of MKIt, false for one that does' do
      assert described_class.older_config?('0011_old.cfg')
      refute described_class.older_config?('0010_new.cfg')
    end

    it 'is false for a config that is not there (there is nothing to write again)' do
      refute described_class.older_config?('0099_none.cfg')
    end
  end

  # a config whose service is gone points at an address that no longer exists: HAProxy cannot bind it and does not start
  describe '.remove_orphan_configs' do
    before do
      MKIt::Config.stubs(:mkit).returns('haproxy' => { 'config_dir' => dir })
      %w[0000_defaults.cfg 0010_httpbin.cfg 0011_gone.cfg 0012_other.cfg notes.txt].each { |f| File.write("#{dir}/#{f}", f) }
    end

    it 'removes the service configs that no service owns, and says which' do
      removed = described_class.remove_orphan_configs(keep: %w[0010_httpbin.cfg])

      assert_equal %w[0011_gone.cfg 0012_other.cfg], removed.sort
      assert_equal %w[0000_defaults.cfg 0010_httpbin.cfg notes.txt], Dir.children(dir).sort
    end

    it 'never removes the defaults' do
      described_class.remove_orphan_configs(keep: [])

      assert File.exist?("#{dir}/0000_defaults.cfg")
    end

    it 'removes nothing when every config has its service' do
      removed = described_class.remove_orphan_configs(keep: %w[0010_httpbin.cfg 0011_gone.cfg 0012_other.cfg])

      assert_empty removed
    end
  end
end
