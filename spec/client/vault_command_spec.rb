# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'mkit/client/vault_command'

describe MKIt::VaultCommand do
  let(:ref) { 'vault://mkit/secret/db/api#PASS' }

  def command(input = '', tty: false)
    io = StringIO.new(input)
    io.define_singleton_method(:tty?) { tty }
    io.define_singleton_method(:noecho) { |&block| block.call(self) } if tty
    described_class.new(input: io, output: StringIO.new)
  end

  it 'reads a secret with the reference in the address, escaped (the # is not a fragment)' do
    request, data = command.build('get', ref: ref)

    assert_equal({ verb: 'get', uri: '/mkit/vault/secret?ref=vault%3A%2F%2Fmkit%2Fsecret%2Fdb%2Fapi%23PASS' }, request)
    assert_empty data
  end

  it 'asks for the value with show=true' do
    request, = command.build('get', ref: ref, show: 'true')

    assert request[:uri].end_with?('&show=true')
  end

  it 'lists, removes and tests by their routes' do
    assert_equal ['get', '/mkit/vault/list?ref=vault%3A%2F%2Fmkit%2Fsecret%2Fdb'],
                 command.build('ls', ref: 'vault://mkit/secret/db').first.values
    assert_equal 'delete', command.build('rm', ref: ref).first[:verb]
    assert_equal '/mkit/vault/test/mkit', command.build('test', name: 'mkit').first[:uri]
    assert_equal '/mkit/vault/test/mkit?ref=vault%3A%2F%2Fmkit%2Fsecret%2Fdb',
                 command.build('test', name: 'mkit', ref: 'vault://mkit/secret/db').first[:uri]
  end

  describe 'set' do
    it 'puts the value read from a pipe in the body, less the last new line, and never in the address' do
      request, data = command("p4ss word\n").build('set', ref: ref)

      assert_equal 'put', request[:verb]
      assert_equal 'p4ss word', data[:body]
      refute_includes request[:uri], 'p4ss'
    end

    it 'keeps a value that has a new line inside' do
      assert_equal "a\nb", command("a\nb\n").build('set', ref: ref).last[:body]
    end

    it 'asks for the value without echo on a terminal, saying so on the output' do
      output = StringIO.new
      input = StringIO.new("t3rm\n")
      input.define_singleton_method(:tty?) { true }
      input.define_singleton_method(:noecho) { |&block| block.call(self) }
      _, data = described_class.new(input: input, output: output).build('set', ref: ref)

      assert_equal 't3rm', data[:body]
      assert_match(/Value for #{Regexp.escape(ref)}/, output.string)
      refute_includes output.string, 't3rm'
    end

    it 'refuses an empty value' do
      assert_raises(InvalidParametersException) { command('').build('set', ref: ref) }
      assert_raises(InvalidParametersException) { command("\n").build('set', ref: ref) }
    end
  end
end
