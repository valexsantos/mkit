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
    it 'writes a text message to stdout, as it comes' do
      client.show("ls\r\n")

      assert_equal "ls\r\n", out.string
      assert_equal '', err.string
    end

    it 'writes a binary message (the stderr of the command) to stderr' do
      client.show('oops'.bytes)

      assert_equal 'oops', err.string
      assert_equal '', out.string
    end

    it 'keeps a multibyte character of stderr whole' do
      client.show('ção'.bytes)

      assert_equal 'ção', err.string.force_encoding('UTF-8')
    end
  end

  describe 'the input, when there is no terminal' do
    it 'sends what is read from stdin and then says there is no more (an empty binary message)' do
      sent = []
      client(stdin("one\ntwo\n")).pump_input(->(data) { sent << data })

      assert_equal "one\ntwo\n", sent[0..-2].join
      assert_equal [], sent.last
    end

    it 'only says there is no more when stdin is empty' do
      sent = []
      client(stdin('')).pump_input(->(data) { sent << data })

      assert_equal [[]], sent
    end
  end

  describe 'a terminal' do
    it 'is not read as a pipe: the stdin of a terminal is raw, and ends the connection when it cannot be' do
      assert_predicate client(stdin(tty: true)), :tty?
      refute_predicate client(stdin(tty: false)), :tty?
    end
  end

  describe 'the keyboard of a terminal' do
    # a terminal that tells when it is back to normal, and a key that never comes
    class RawTerminal
      attr_reader :raw_now

      def initialize
        @keys = Queue.new
        @raw_now = false
      end

      def tty? = true

      def raw
        @raw_now = true
        yield
      ensure
        @raw_now = false
      end

      def getc = @keys.pop
    end

    it 'is back to normal when the input ends (the connection failed): the error must not be written in raw mode' do
      terminal = RawTerminal.new
      c = described_class.new('ws://h:1/exec', {}, stdin: terminal, stdout: out, stderr: err)
      c.start_input(->(_) {})
      sleep 0.05 until terminal.raw_now
      c.stop_input

      refute terminal.raw_now
    end

    it 'does not fail when there was no input to stop' do
      described_class.new('ws://h:1/exec', {}, stdin: stdin, stdout: out, stderr: err).stop_input
    end
  end
end
