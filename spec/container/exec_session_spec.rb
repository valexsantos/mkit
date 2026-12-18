# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'mkit/container/errors'
require 'mkit/container/exec_session'

describe MKIt::Container::ExecSession do
  let(:io) { StringIO.new }
  let(:status) { mock('status') }
  let(:session) { described_class.new(io, status: status, wait: 0) }

  it 'is the stream of the exec: it reads, writes and closes it' do
    session.write('ls')
    assert_equal 'ls', io.string
    session.close
    assert_predicate session, :closed?
  end

  it 'says how the command ended' do
    status.expects(:call).returns('Running' => false, 'ExitCode' => 3)

    assert_equal 3, session.exit_code
  end

  it 'waits for the runtime to say it, while the command is still running' do
    status.stubs(:call).returns({ 'Running' => true, 'ExitCode' => 0 }, { 'Running' => true }, { 'Running' => false, 'ExitCode' => 7 })

    assert_equal 7, session.exit_code
  end

  it 'does not know when the runtime does not say, or the exec is gone' do
    status.stubs(:call).returns({ 'Running' => true })
    assert_nil session.exit_code

    status.stubs(:call).returns(nil)
    assert_nil described_class.new(io, status: status, wait: 0).exit_code
  end

  it 'does not know when the runtime cannot be asked' do
    status.stubs(:call).raises(MKIt::Container::Error, 'boom')

    assert_nil session.exit_code
  end
end
