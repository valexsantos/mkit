# frozen_string_literal: true

require 'spec_helper'
require 'time'
require 'mkit/app/helpers/service_list'

describe MKIt::ServiceList do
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
  FakeService = Struct.new(:id, :name, :lease, :ingress, :pod, :status, :autoscaled, :hpa_enabled, :tags) do
    def autoscaled?
      autoscaled
    end
  end

  def pod(name, phase: 'RUNNING', ready: true, restarts: 0, ip: '10.0.0.5', age: 180, next_restart: nil, error: nil,
          live: true)
    FakePod.new(name, phase, ready, restarts, ip, NOW - age, next_restart, error, live, live ? NOW - age : nil)
  end

  def service(pods, id: 1)
    FakeService.new(id, 'web', Lease.new('10.0.0.2'), Ingress.new([Frontend.new('http', 80, false)]), pods, 'RUNNING')
  end

  def render(services)
    described_class.new(services, now: NOW).to_s
  end

  def lines(services)
    render(services).lines.map(&:chomp)
  end

  let(:pods) { [pod('web-1'), pod('web-2', phase: 'STARTING', ready: false), pod('web-3', phase: 'STARTING', ready: false)] }

  describe 'a service that can be autoscaled' do
    def autoscaled(enabled)
      service(pods).tap { |srv| srv.autoscaled = true and srv.hpa_enabled = enabled }
    end

    it 'says so when its autoscaler is off' do
      assert_match(/1\/3 \(autoscaler off\)$/, lines([autoscaled(false)])[1])
    end

    it 'says nothing when it is on, or when the service has no autoscaler' do
      assert_match(/RUNNING  1\/3$/, lines([autoscaled(true)])[1])
      assert_match(/RUNNING  1\/3$/, lines([service(pods)])[1])
    end
  end

  describe 'service lines' do
    it 'has a header and one line per service, with ready/total pods' do
      assert_equal ['ID  NAME  ADDR      PORTS    STATUS   PODS',
                    '1   web   10.0.0.2  http/80  RUNNING  1/3'],
                   lines([service(pods)]).reject { |l| l.start_with?(' ') }
    end

    it 'aligns the services' do
      out = lines([service([], id: 1), service([], id: 22).tap { |s| s.name = 'longer-name' }])

      assert_equal out[1].index('10.0.0.2'), out[2].index('10.0.0.2')
    end

    it 'shows 0/0 for a service without pods and no lines under it' do
      assert_equal 2, lines([service([])]).size
      assert lines([service([])]).last.end_with?('0/0')
    end

    it 'shows ssl ports with the mode suffixed by s' do
      srv = service([])
      srv.ingress.frontends = [Frontend.new('http', 443, true)]

      assert_includes lines([srv]).last, 'https/443'
    end

    it 'shows a dash for a service that is still being created and has no ingress yet' do
      srv = service([])
      srv.ingress = nil

      assert_includes lines([srv]).last.split, '-'
    end

    it 'shows a dash without ports' do
      srv = service([])
      srv.ingress.frontends = []

      assert_includes lines([srv]).last.split, '-'
    end
  end

  describe 'pod lines' do
    def pod_lines(pods)
      lines([service(pods)])[2..]
    end

    it 'lists the pods under their service, indented' do
      out = lines([service(pods)])

      assert_equal 5, out.size
      assert(out[2..].all? { |l| l.start_with?('      web-') })
    end

    it 'shows name, phase, ready, ip, restarts, age and up' do
      assert_equal ['      web-1  RUNNING  ready  10.0.0.5  restarts=0  age=3m  up=3m'], pod_lines([pod('web-1')])
    end

    it 'shows not ready pods and their restarts' do
      line = pod_lines([pod('web-1', phase: 'STARTING', ready: false, restarts: 2)]).first

      assert_equal '      web-1  STARTING  not-ready  10.0.0.5  restarts=2  age=3m  up=3m', line
    end

    it 'aligns the columns of the pods of all services' do
      out = lines([service([pod('web-1')], id: 1), service([pod('web-22', phase: 'STARTING', ready: false)], id: 2)])
      pod_lines = out.select { |l| l.start_with?('      ') }

      assert_equal pod_lines[0].index('RUNNING'), pod_lines[1].index('STARTING')
      assert_equal pod_lines[0].index('ready'), pod_lines[1].index('not-ready')
    end

    it 'puts the pods under the service they belong to' do
      out = lines([service([pod('a')], id: 1), service([], id: 2), service([pod('b')], id: 3)])

      assert_equal %w[ID 1 a 2 3 b], out.map { |l| l.split.first }
    end

    it 'shows when a restarting pod will be restarted' do
      line = pod_lines([pod('web-1', phase: 'RESTARTING', ready: false, restarts: 4, next_restart: NOW + 12, live: false)]).first

      assert line.end_with?('up=-  (restart in 12s)')
    end

    it 'shows the creation error of a failed pod and a dash for the missing ip' do
      line = pod_lines([pod('web-1', phase: 'FAILED', ready: false, ip: nil, error: 'no such image', live: false)]).first

      assert_equal '      web-1  FAILED  not-ready  -  restarts=0  age=3m  up=-  (no such image)', line
    end

    it 'does not show a restart time that is already past' do
      line = pod_lines([pod('web-1', phase: 'RESTARTING', ready: false, next_restart: NOW - 5, live: false)]).first

      assert line.end_with?('up=-')
    end
  end

  describe 'age and up' do
    {45 => '45s', 180 => '3m', 7200 => '2h', 200_000 => '2d'}.each do |secs, text|
      it "formats #{secs}s as #{text}" do
        assert lines([service([pod('p', age: secs)])]).last.end_with?("age=#{text}  up=#{text}")
      end
    end
  end

  describe 'tags' do
    def tagged(tags, id: 1)
      service([pod('a')], id: id).tap { |srv| srv.tags = tags }
    end

    it 'has no column when no service has tags' do
      refute_match(/TAGS/, render([tagged([])]))
    end

    it 'has a TAGS column when one has them, and a dash for the others' do
      rows = lines([tagged(%w[load-test kafka]), tagged([], id: 2)]).reject { |l| l.start_with?(' ') }

      assert_match(/PODS\s+TAGS\z/, rows[0])
      assert_match(/1\/1\s+load-test,kafka\z/, rows[1])
      assert_match(/1\/1\s+-\z/, rows[2])
    end
  end

  describe 'when the runtime is away' do
    it 'says it in a line and tells the states as UNKNOWN, with no pod ready' do
      text = described_class.new([service([pod('a')])], now: NOW, notice: 'runtime not ready, 2 waiting').to_s

      assert_equal 'runtime not ready, 2 waiting', text.lines.first.chomp
      assert_match(/UNKNOWN\s+0\/1/, text)
      assert_match(/a\s+UNKNOWN\s+not-ready/, text)
      refute_match(/RUNNING/, text)
    end
  end
end
