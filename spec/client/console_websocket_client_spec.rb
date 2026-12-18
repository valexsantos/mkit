# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'mkit/client/console_websocket_client'

# `mkit exec`: with a terminal it is the console it always was; without one (a script, CI, a pipe) it must not need a
# terminal, keep stdout and stderr apart and exit with the exit code of the command
describe MKIt::ConsoleWebSocketClient do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }

  def stdin(text = '', tty: false)
    StringIO.new(text).tap { |io| io.define_singleton_method(:tty?) { tty } }
  end

  def client(input = stdin)
    described_class.new('ws://h:1/services/web/pods/exec?varargs=x', {}, stdin: input, stdout: out, stderr: err)
  end

  describe '.exit_code_from' do
    it 'reads the exit code of the command from the code the server closes with (4000 + the code)' do
      assert_equal 0, described_class.exit_code_from(4000)
      assert_equal 3, described_class.exit_code_from(4003)
      assert_equal 255, described_class.exit_code_from(4255)
    end

    it 'does not know it for a normal close or another code' do
      [1000, 1006, 1011, 4256, 3999, nil].each { |code| assert_nil described_class.exit_code_from(code) }
    end
  end

  describe 'the address' do
    it 'asks for a tty when there is a terminal' do
      assert_equal 'ws://h:1/services/web/pods/exec?varargs=x', client(stdin(tty: true)).uri
    end

    it 'says there is none when there is not (the output of the command comes apart)' do
      assert_equal 'ws://h:1/services/web/pods/exec?varargs=x&tty=false', client(stdin(tty: false)).uri
    end

    it 'adds it to an address that has no query yet' do
      c = described_class.new('ws://h:1/exec', {}, stdin: stdin, stdout: out, stderr: err)

      assert_equal 'ws://h:1/exec?tty=false', c.uri
    end
  end

  describe 'what comes from the server' do
    it 'writes the output as it comes, with a terminal (one stream)' do
      client(stdin(tty: true)).show("ls\r\n")

      assert_equal "ls\r\n", out.string
      assert_equal '', err.string
    end

    it 'without a terminal writes the stdout to stdout and the stderr to stderr' do
      c = client
      c.show({ stream: 'stdout', data: "to-out\n" }.to_json)
      c.show({ stream: 'stderr', data: "to-err\n" }.to_json)

      assert_equal "to-out\n", out.string
      assert_equal "to-err\n", err.string
    end

    it 'keeps a multibyte character of stderr whole' do
      client.show({ stream: 'stderr', data: 'ção' }.to_json)

      assert_equal 'ção', err.string
    end

    it 'ignores what is not a message of the stream (the output is not touched)' do
      client.show('not json')

      assert_equal '', out.string + err.string
    end
  end

  describe 'the input, when there is no terminal' do
    it 'sends what is read from stdin and then says there is no more' do
      sent = []
      client(stdin("one\ntwo\n")).pump_input(->(data) { sent << JSON.parse(data) })

      assert_equal "one\ntwo\n", sent[0..-2].map { |m| m['stdin'] }.join
      assert_equal({ 'eof' => true }, sent.last)
    end

    it 'only says there is no more when stdin is empty' do
      sent = []
      client(stdin('')).pump_input(->(data) { sent << JSON.parse(data) })

      assert_equal [{ 'eof' => true }], sent
    end
  end

  describe 'a terminal' do
    it 'is not read as a pipe: the stdin of a terminal is raw, and ends the connection when it cannot be' do
      assert_predicate client(stdin(tty: true)), :tty?
      refute_predicate client(stdin(tty: false)), :tty?
    end
  end
end
