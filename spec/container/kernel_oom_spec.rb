# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'
require 'mkit/container/kernel_oom'

# The kernel log says when it killed a container for its memory (what Podman 4.9 does not say in its API).
describe MKIt::Container::KernelOom do
  let(:id) { 'd50bdb71bb0fd5d6129c26e156a23602ca4404e337a2a3f8512c72efcb516c8d' }
  let(:other) { '9bdea6fa1d4001a19431949ce02e4256e3464cb8cfc1746daa7f39de1ce3f4dc' }

  def log(*lines)
    file = Tempfile.new('kmsg')
    file.write(lines.join("\n") << "\n")
    file.flush
    (@files ||= []) << file
    described_class.new(path: file.path)
  end

  after { @files&.each(&:close!) }

  def oom_line(container_id, kind: 'libpod')
    "6,1503,246876548453,-;oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=container,mems_allowed=0," \
      "oom_memcg=/machine.slice/#{kind}-#{container_id}.scope,task_memcg=/machine.slice/#{kind}-#{container_id}.scope/container,task=tail,pid=344388,uid=0"
  end

  it 'says yes for the container the kernel killed for its memory' do
    assert log('6,1,2,-;tail invoked oom-killer: gfp_mask=0x100cca', oom_line(id)).killed?(id)
  end

  it 'says so for a container of Docker too' do
    assert log(oom_line(id, kind: 'docker')).killed?(id)
  end

  it 'says no for another container, and for a log without it' do
    refute log(oom_line(other)).killed?(id)
    refute log('6,1,2,-;eth0: link up').killed?(id)
  end

  it 'does not take the id of a container that is only named in some other line' do
    refute log("6,1,2,-;libpod-#{id}.scope: Deactivated successfully.").killed?(id)
  end

  it 'does not know without a log, without a permission to read it, or without an id' do
    refute described_class.new(path: '/nonexistent/kmsg').killed?(id)
    refute log(oom_line(id)).killed?(nil)
    refute log(oom_line(id)).killed?('')
  end
end
