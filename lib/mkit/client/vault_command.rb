# frozen_string_literal: true

require 'cgi'
require 'io/console'
require 'mkit/client/command_parser'

module MKIt
  # `mkit vault`: what to ask of the server for each form of the command. The value of `set` is read here, from the
  # keyboard without echo or from the standard input, and goes in the body of the request: never in the address, in
  # the arguments of the command or in the history of the shell.
  class VaultCommand
    ROUTES = { 'get' => ['get', '/mkit/vault/secret'], 'ls' => ['get', '/mkit/vault/list'],
               'rm' => ['delete', '/mkit/vault/secret'], 'set' => ['put', '/mkit/vault/secret'] }.freeze

    # input: where the value is read from (the standard input); output: where it is asked for (the terminal)
    def initialize(input: $stdin, output: $stderr)
      @input = input
      @output = output
    end

    # => [{ verb:, uri: }, data] for MKIt::HttpClient#request; data has the :body of a `set`
    def build(verb, data)
      return [{ verb: 'get', uri: test_uri(data) }, {}] if verb == 'test'

      http_verb, path = ROUTES.fetch(verb)
      uri = "#{path}?ref=#{CGI.escape(data[:ref])}#{'&show=true' if data[:show] == 'true'}"
      [{ verb: http_verb, uri: uri }, verb == 'set' ? { body: value_of(data[:ref]) } : {}]
    end

    private

    def test_uri(data)
      uri = "/mkit/vault/test/#{CGI.escape(data[:name])}"
      data[:ref].to_s.empty? ? uri : "#{uri}?ref=#{CGI.escape(data[:ref])}"
    end

    # from a terminal it is asked for (nothing is echoed); from a pipe or a file all of it is the value, less the last
    # new line
    def value_of(ref)
      value = if @input.respond_to?(:tty?) && @input.tty?
                @output.print("Value for #{ref}: ")
                @input.noecho(&:gets).tap { @output.puts }.to_s
              else
                @input.read.to_s
              end
      value = value.delete_suffix("\n").delete_suffix("\r")
      raise InvalidParametersException, 'The value is empty: nothing to write.' if value.empty?

      value
    end
  end
end
