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
end
