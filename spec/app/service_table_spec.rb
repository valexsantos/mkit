# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/app/helpers/service_table'

describe MKIt::ServiceTable do
  NOW = Time.utc(2026, 11, 30, 12, 0, 0)

  Frontend = Struct.new(:mode, :port, :ssl) do
    def ssl?
      ssl
    end
  end
  Ingress = Struct.new(:frontends)
  Lease = Struct.new(:ip)
  FakePod = Struct.new(:name, :phase, :ready, :restart_count, :ip, :created_at, :next_restart_at, :creation_error, :live, :started_at) do
    def ready?
      ready
    end

    def live?
      live
    end
  end
  FakeService = Struct.new(:id, :name, :lease, :ingress, :pod, :status)

  def pod(name, phase: 'RUNNING', ready: true, restarts: 0, ip: '10.0.0.5', age: 180, next_restart: nil, error: nil,
          live: true)
    FakePod.new(name, phase, ready, restarts, ip, NOW - age, next_restart, error, live, live ? NOW - age : nil)
  end

  def service(pods, id: 1)
    FakeService.new(id, 'web', Lease.new('10.0.0.2'), Ingress.new([Frontend.new('http', 80, false)]), pods, 'RUNNING')
  end

  def rows(table_text)
    table_text.lines.reject { |l| l.start_with?('+') }.map { |l| l.split('|').map(&:strip).reject(&:empty?) }
  end

  let(:pods) { [pod('web-1'), pod('web-2', phase: 'STARTING', ready: false), pod('web-3', phase: 'STARTING', ready: false)] }

  it 'shows ready/total followed by the pod names by default' do
    out = described_class.new([service(pods)], now: NOW).to_s

    assert_equal [%w[id name addr ports pods status], ['1', 'web', '10.0.0.2', 'http/80', '1/3 web-1 web-2 web-3', 'RUNNING']],
                 rows(out)
  end

  it 'shows 0/0 for a service without pods' do
    assert_equal '0/0', rows(described_class.new([service([])], now: NOW).to_s)[1][4]
  end

  it 'shows ssl ports with the mode suffixed by s' do
    srv = service([])
    srv.ingress.frontends = [Frontend.new('http', 443, true)]

    assert_equal 'https/443', rows(described_class.new([srv], now: NOW).to_s)[1][3]
  end

  describe 'with pods' do
    def render(services, **opts)
      described_class.new(services, pods: true, now: NOW, **opts).to_s
    end

    def list(pods)
      render([service(pods)]).split("\n\n", 2).last.lines.map(&:chomp)
    end

    it 'keeps the services table as it is' do
      assert_equal described_class.new([service(pods)], now: NOW).to_s, render([service(pods)]).split("\n\n").first + "\n"
    end

    it 'lists the pods under the service name, indented' do
      lines = list(pods)

      assert_equal 'web', lines.first
      assert(lines[1..].all? { |l| l.start_with?('  web-') })
    end

    it 'has one line per pod' do
      assert_equal 4, list(pods).size
    end

    it 'shows name, phase, ready, ip, restarts and age' do
      assert_equal ['web', '  web-1  RUNNING  ready  10.0.0.5  restarts=0  age=3m  up=3m'], list([pod('web-1')])
    end

    it 'shows not ready pods and their restarts' do
      line = list([pod('web-1', phase: 'STARTING', ready: false, restarts: 2)])[1]

      assert_equal '  web-1  STARTING  not-ready  10.0.0.5  restarts=2  age=3m  up=3m', line
    end

    it 'aligns the columns of the pods' do
      lines = list([pod('web-1'), pod('web-22', phase: 'STARTING', ready: false)])

      assert_equal lines[1].index('RUNNING'), lines[2].index('STARTING')
      assert_equal lines[1].index('ready'), lines[2].index('not-ready')
    end

    it 'shows when a restarting pod will be restarted' do
      line = list([pod('web-1', phase: 'RESTARTING', ready: false, restarts: 4, next_restart: NOW + 12, live: false)])[1]

      assert line.end_with?('up=-  (restart in 12s)')
    end

    it 'shows the creation error of a failed pod and a dash for the missing ip' do
      line = list([pod('web-1', phase: 'FAILED', ready: false, ip: nil, error: 'no such image', live: false)])[1]

      assert_equal '  web-1  FAILED  not-ready  -  restarts=0  age=3m  up=-  (no such image)', line
    end

    it 'does not show a restart time that is already past' do
      line = list([pod('web-1', phase: 'RESTARTING', ready: false, next_restart: NOW - 5, live: false)])[1]

      assert line.end_with?('up=-')
    end

    it 'groups the pods by service and leaves out the services without pods' do
      out = render([service([pod('a')], id: 1), service([], id: 2), service([pod('b')], id: 3)])

      assert_equal ['web', '  a  RUNNING  ready  10.0.0.5  restarts=0  age=3m  up=3m', 'web', '  b  RUNNING  ready  10.0.0.5  restarts=0  age=3m  up=3m'],
                   out.split("\n\n", 2).last.lines.map(&:chomp)
    end
  end

  describe 'age' do
    {45 => '45s', 180 => '3m', 7200 => '2h', 200_000 => '2d'}.each do |secs, text|
      it "formats #{secs}s as #{text}" do
        out = described_class.new([service([pod('p', age: secs)])], pods: true, now: NOW).to_s

        assert out.lines.last.end_with?("age=#{text}  up=#{text}\n")
      end
    end
  end
end
