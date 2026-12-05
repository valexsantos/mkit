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
