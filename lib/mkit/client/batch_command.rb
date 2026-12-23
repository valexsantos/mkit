# frozen_string_literal: true

require 'cgi'
require 'json'
require 'mkit/client/command_exited'
require 'mkit/client/request_failed'

module MKIt
  # `mkit start|stop|restart|rm --tag a,b`: the same operation on every service that has all of the tags. It lists the
  # services first (and asks, unless the operation is harmless or `--yes` came), then asks the server for each one, with
  # the requests of the commands of one service. One that fails is reported and the others go on.
  class BatchCommand
    Operation = Struct.new(:verb, :suffix, :done, :ask)

    OPERATIONS = {
      'start' => Operation.new('put', '/start', 'started', false),
      'stop' => Operation.new('put', '/stop', 'stopped', true),
      'restart' => Operation.new('put', '/restart', 'restarted', true),
      'rm' => Operation.new('delete', '', 'removed', true)
    }.freeze

    # http: what sends a request ({ verb:, uri: }, data) and answers the body; input: where the answer is read from;
    # output: where it all is said
    def initialize(http:, input: $stdin, output: $stdout, error: $stderr)
      @http = http
      @input = input
      @output = output
      @error = error
    end

    # operation: 'start', 'stop', 'restart' or 'rm'; tags: "a,b" (all of them); yes: nobody to ask. Raises CommandExited
    # when nothing was done as asked (no service, not confirmed, or one that failed).
    def run(operation, tags, yes: false)
      what = OPERATIONS.fetch(operation)
      services = services_with(tags)
      fail_with("No service has all of the tags #{tags}.") if services.empty?

      list(services, tags)
      confirm(operation, what, services) if what.ask && !yes
      report(operation, what, services, services.reject { |service| apply(operation, what, service) })
    end

    private

    def report(operation, what, services, failed)
      @output.puts "#{operation}: #{services.size - failed.size} of #{services.size} #{what.done}"
      raise CommandExited, 1 if failed.any?
    end

    def services_with(tags)
      JSON.parse(@http.call({ verb: 'get', uri: "/api/v1/services?tag=#{CGI.escape(tags)}" }, {}))
    rescue MKIt::RequestFailed => e
      raise MKIt::RequestFailed, said(e) # the JSON API says it as { error: { message } }
    end

    def said(failure)
      JSON.parse(failure.message).dig('error', 'message') || failure.message
    rescue JSON::ParserError
      failure.message
    end

    def list(services, tags)
      @output.puts "#{services.size} service(s) with all of the tags #{tags}:"
      width = services.map { |s| s['name'].size }.max
      services.each do |s|
        @output.puts "  #{s['name'].ljust(width)}  #{s['status']}  #{s['pods_total']} pod(s)"
      end
    end

    # nothing is done without a yes: from a pipe or a file there is nobody to ask, and `--yes` says it
    def confirm(operation, what, services)
      fail_with("Not a terminal: say --yes to #{operation} them.") unless @input.respond_to?(:tty?) && @input.tty?

      @output.print "#{operation.capitalize} #{services.size == 1 ? 'it' : 'them'}? [y/N] "
      answer = @input.gets.to_s.strip.downcase
      fail_with("Nothing was #{what.done}.") unless %w[y yes].include?(answer)
    end

    def apply(operation, what, service)
      @http.call({ verb: what.verb, uri: "/services/#{service['id']}#{what.suffix}" }, {})
      @output.puts "  #{service['name']}: ok"
      true
    rescue MKIt::RequestFailed => e
      @error.puts "  #{service['name']}: #{operation} failed: #{e.message.lines.first.to_s.strip}"
      false
    end

    def fail_with(message)
      @output.flush # what was listed comes before what is said about it
      @error.puts message
      raise CommandExited, 1
    end
  end
end
