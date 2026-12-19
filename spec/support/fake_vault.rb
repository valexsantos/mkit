# frozen_string_literal: true

require 'socket'
require 'json'

# Tiny fake vault over HTTP on 127.0.0.1.
# routes[[verb, path]] = [status, body] (body: a Hash/Array is sent as JSON, a String as it is); unknown routes answer
# 404. Every request is recorded as { verb:, target:, headers:, body: } (the target keeps the query).
module FakeVault
  def with_fake_vault(routes)
    server = TCPServer.new('127.0.0.1', 0)
    requests = []
    thread = Thread.new { serve_vault(server, routes, requests) }
    yield "http://127.0.0.1:#{server.addr[1]}", requests
  ensure
    thread&.kill
    server&.close
  end

  private

  def serve_vault(server, routes, requests)
    loop do
      client = server.accept
      verb, target, = client.gets.to_s.split
      headers = read_vault_headers(client)
      body = headers['content-length'].to_i.positive? ? client.read(headers['content-length'].to_i) : nil
      requests << { verb: verb, target: target, headers: headers, body: body }
      status, answer = routes[[verb, target.split('?').first]] || [404, { 'errors' => [] }]
      answer = JSON.generate(answer) unless answer.is_a?(String)
      client.write "HTTP/1.1 #{status} X\r\nContent-Type: application/json\r\nContent-Length: #{answer.bytesize}\r\n" \
                   "Connection: close\r\n\r\n#{answer}"
      client.close
    end
  end

  def read_vault_headers(client)
    headers = {}
    while (line = client.gets) && line != "\r\n"
      key, value = line.split(':', 2)
      headers[key.downcase] = value.to_s.strip
    end
    headers
  end
end

Minitest::Spec.include FakeVault
