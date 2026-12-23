# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'mkit/client/batch_command'

describe MKIt::BatchCommand do
  let(:web) { { 'id' => 1, 'name' => 'web', 'status' => 'RUNNING', 'pods_total' => 2 } }
  let(:consumer) { { 'id' => 7, 'name' => 'consumer', 'status' => 'STOPPED', 'pods_total' => 1 } }
  let(:sent) { [] }
  let(:output) { StringIO.new }
  let(:error) { StringIO.new }
  let(:found) { [web, consumer] }
  let(:failing) { [] }

  def terminal(text)
    StringIO.new(text).tap { |io| io.define_singleton_method(:tty?) { true } }
  end

  def command(input: StringIO.new)
    http = lambda do |request, _data|
      sent << request
      raise MKIt::RequestFailed, "Couldn't do it\nmore" if failing.any? { |id| request[:uri].include?("/services/#{id}") }

      request[:uri].start_with?('/api/v1/services') ? found.to_json : "ID NAME\n"
    end
    described_class.new(http: http, input: input, output: output, error: error)
  end

  it 'asks the server for the services that have the tags, escaped' do
    command.run('start', 'load-test,kafka')

    assert_equal({ verb: 'get', uri: '/api/v1/services?tag=load-test%2Ckafka' }, sent.first)
  end

  it 'starts every service without asking: it is harmless' do
    command.run('start', 'a')

    assert_equal [{ verb: 'put', uri: '/services/1/start' }, { verb: 'put', uri: '/services/7/start' }], sent.drop(1)
    assert_match(/2 service\(s\) with all of the tags a:/, output.string)
    assert_match(/web +RUNNING +2 pod\(s\)/, output.string)
    assert_match(/start: 2 of 2 started/, output.string)
  end

  it 'lists the services and asks before it stops them, and goes on with a yes' do
    command(input: terminal("y\n")).run('stop', 'a')

    assert_match(/Stop them\? \[y\/N\]/, output.string)
    assert_equal ['/services/1/stop', '/services/7/stop'], sent.drop(1).map { |r| r[:uri] }
  end

  it 'does nothing with an answer that is not a yes' do
    ["\n", "n\n", "yeah no\n"].each do |answer|
      sent.clear
      error.truncate(0)
      error.rewind

      assert_raises(MKIt::CommandExited) { command(input: terminal(answer)).run('rm', 'a') }
      assert_equal 1, sent.size
      assert_match(/Nothing was removed/, error.string)
    end
  end

  it 'does not ask with --yes, and removes with DELETE' do
    command.run('rm', 'a', yes: true)

    assert_equal [{ verb: 'delete', uri: '/services/1' }, { verb: 'delete', uri: '/services/7' }], sent.drop(1)
  end

  it 'refuses to go on without a terminal to ask in, and without --yes' do
    error_status = assert_raises(MKIt::CommandExited) { command(input: StringIO.new("y\n")).run('restart', 'a') }

    assert_equal 1, error_status.status
    assert_match(/Not a terminal: say --yes to restart them/, error.string)
    assert_equal 1, sent.size
  end

  describe 'when no service has the tags' do
    let(:found) { [] }

    it 'is an error, and nothing else is sent' do
      assert_raises(MKIt::CommandExited) { command.run('stop', 'zzz', yes: true) }

      assert_match(/No service has all of the tags zzz/, error.string)
      assert_equal 1, sent.size
    end
  end

  describe 'when a service fails' do
    let(:failing) { [1] }

    it 'says which and why, goes on with the others, and ends with 1' do
      status = assert_raises(MKIt::CommandExited) { command.run('stop', 'a', yes: true) }

      assert_equal 1, status.status
      assert_match(/web: stop failed: Couldn't do it/, error.string)
      refute_match(/more/, error.string)
      assert_match(/consumer: ok/, output.string)
      assert_match(/stop: 1 of 2 stopped/, output.string)
    end
  end

  it 'says the reason of the server for a tag it does not take, not its JSON' do
    http = ->(_request, _data) { raise MKIt::RequestFailed, '{"error":{"code":400,"message":"tag \"X\" must be lower case"}}' }
    failure = assert_raises(MKIt::RequestFailed) { described_class.new(http: http, output: output, error: error).run('stop', 'X') }

    assert_equal 'tag "X" must be lower case', failure.message
  end

  it 'knows only the four operations' do
    assert_raises(KeyError) { command.run('rollout', 'a') }
  end
end
