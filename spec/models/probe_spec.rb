# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'mkit/app/model/probe'
require_relative '../../db/migrate/011_create_probes'

CreateProbes.new.up

describe Probe do
  def http(**attrs)
    { 'type' => 'http', 'port' => 8080, 'path' => '/health' }.merge(attrs.transform_keys(&:to_s))
  end

  def invalid(yaml, message)
    err = assert_raises(MKIt::InvalidConfigurationException) { described_class.validate('liveness', yaml) }
    assert_match(/#{Regexp.escape(message)}/, err.message)
  end

  describe '.build_all' do
    it 'has no probes without a probes section' do
      assert_empty described_class.build_all(nil)
    end

    it 'builds one probe per kind' do
      probes = described_class.build_all('liveness' => http, 'readiness' => { 'type' => 'cmd', 'command' => 'pg_isready' })
      assert_equal %w[liveness readiness], probes.map(&:kind)
      assert_equal %w[http cmd], probes.map(&:probe_type)
    end

    it 'rejects an unknown kind' do
      err = assert_raises(MKIt::InvalidConfigurationException) { described_class.build_all('bogus' => http) }
      assert_match(/bogus/, err.message)
      assert_match(/startup, liveness, readiness/, err.message)
    end

    it 'accepts a startup probe' do
      assert_equal ['startup'], described_class.build_all('startup' => http).map(&:kind)
    end
  end

  describe 'defaults' do
    it 'uses the kubernetes like defaults' do
      probe = described_class.build('liveness', http)
      assert_equal [10, 2, 3, 1, 0], [probe.interval, probe.timeout, probe.failure_threshold,
                                      probe.success_threshold, probe.initial_delay]
    end

    it 'defaults the http path to /' do
      assert_equal '/', described_class.build('liveness', 'type' => 'http', 'port' => 80).path
    end

    it 'takes the configured values' do
      probe = described_class.build('readiness', http(interval: 5, timeout: 1, failure_threshold: 2,
                                                      success_threshold: 3, initial_delay: 15))
      assert_equal [5, 1, 2, 3, 15], [probe.interval, probe.timeout, probe.failure_threshold,
                                      probe.success_threshold, probe.initial_delay]
    end
  end

  describe 'tcp' do
    it 'is built with its port and no path' do
      probe = described_class.build('readiness', { 'type' => 'tcp', 'port' => 5432 })
      assert probe.tcp?
      assert_equal 5432, probe.port
      assert_nil probe.path
      assert_equal({ 'type' => 'tcp', 'port' => 5432 }.merge(described_class::SETTINGS.keys.to_h { |k| [k, probe[k]] }),
                   probe.to_h)
    end
  end

  describe 'validation' do
    it('needs a type') { invalid({ 'port' => 80 }, 'type must be http, tcp, cmd') }
    it('rejects unknown types') { invalid(http(type: 'udp'), 'type must be http, tcp, cmd') }
    it('tcp needs a port') { invalid({ 'type' => 'tcp' }, 'port') }
    it('tcp port is a valid port') { invalid({ 'type' => 'tcp', 'port' => 0 }, 'port') }
    it('tcp has no path to validate') { assert described_class.validate('readiness', { 'type' => 'tcp', 'port' => 5432, 'path' => 'x' }) }
    it('http needs a port') { invalid({ 'type' => 'http' }, 'port') }
    it('http port is a valid port') { invalid(http(port: 70_000), 'port') }
    it('http path starts with /') { invalid(http(path: 'health'), 'path') }
    it('cmd needs a command') { invalid({ 'type' => 'cmd' }, 'command') }
    it('cmd command is not blank') { invalid({ 'type' => 'cmd', 'command' => ' ' }, 'command') }

    %w[interval timeout failure_threshold success_threshold].each do |name|
      it("#{name} is a positive integer") { invalid(http(name => 0), name) }
    end

    it('initial_delay cannot be negative') { invalid(http(initial_delay: -1), 'initial_delay') }
    it('rejects non integers') { invalid(http(interval: 'often'), 'interval') }
  end

  describe '#to_h' do
    it 'describes an http probe' do
      assert_equal({ 'type' => 'http', 'port' => 8080, 'path' => '/health', 'interval' => 10, 'timeout' => 2,
                     'failure_threshold' => 3, 'success_threshold' => 1, 'initial_delay' => 0 },
                   described_class.build('liveness', http).to_h)
    end

    it 'describes a cmd probe' do
      h = described_class.build('readiness', 'type' => 'cmd', 'command' => 'pg_isready').to_h
      assert_equal 'pg_isready', h['command']
      refute h.key?('port')
    end
  end

  describe 'the global defaults (mkit.watchdog.probes)' do
    let(:defaults) { { 'interval' => 30, 'timeout' => 4, 'failure_threshold' => 5, 'success_threshold' => 2, 'initial_delay' => 7 } }

    it 'fills what the service probe does not say' do
      probe = described_class.build('liveness', http(timeout: 1), defaults)
      assert_equal [30, 1, 5, 2, 7], %w[interval timeout failure_threshold success_threshold initial_delay].map { |n| probe[n] }
    end

    it 'uses the watchdog defaults of the code when none are given' do
      probe = described_class.build('liveness', http)
      assert_equal [10, 2, 3, 1, 0], %w[interval timeout failure_threshold success_threshold initial_delay].map { |n| probe[n] }
    end

    it 'applies them to every probe of the service' do
      probes = described_class.build_all({ 'liveness' => http, 'readiness' => http }, defaults)
      assert_equal [30, 30], probes.map(&:interval)
    end

    it 'rejects a default that is not valid, saying where it comes from' do
      err = assert_raises(MKIt::InvalidConfigurationException) do
        described_class.build('liveness', http, defaults.merge('interval' => 0))
      end
      assert_match(/watchdog.probes default interval/, err.message)
    end
  end
end
