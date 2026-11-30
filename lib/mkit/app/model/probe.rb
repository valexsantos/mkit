# frozen_string_literal: true

require 'mkit/watchdog/settings'

# An optional health check of a service, run against each of its pods by the watchdog.
#  Each one is `type: http` (port + path), `type: tcp` (port accepts a connection) or `type: cmd` (command in the
#  container).
#  - startup:   the application finished starting; until it passes liveness and readiness do not run, and when it
#               keeps failing the container is restarted (it has failure_threshold * interval seconds to start)
#  - liveness:  the container is working; when it keeps failing the container is restarted
#  - readiness: the container can take traffic; while it fails the pod stays out of the proxy
class Probe < ActiveRecord::Base
  KINDS = %w[startup liveness readiness].freeze
  TYPES = %w[http tcp cmd].freeze
  SETTINGS = { 'interval' => 1, 'timeout' => 1, 'failure_threshold' => 1, 'success_threshold' => 1,
               'initial_delay' => 0 }.freeze

  belongs_to :service

  # { 'startup' => {...}, 'liveness' => {...}, 'readiness' => {...} } (the `probes` section of a service), nil without it
  # `defaults` are the settings the probe does not give (mkit.watchdog.probes), kept in the probe when it is built
  def self.build_all(yaml, defaults = MKIt::Watchdog.settings.dig('probes'))
    return [] if yaml.nil?

    yaml.map do |kind, config|
      raise_bad_configuration "probe #{kind} is unknown, use #{KINDS.join(', ')}" unless KINDS.include?(kind.to_s)

      build(kind.to_s, config, defaults)
    end
  end

  def self.build(kind, yaml, defaults = MKIt::Watchdog.settings.dig('probes'))
    validate(kind, yaml)
    validate_settings(kind, defaults, 'watchdog.probes default ')
    probe = new(kind: kind, probe_type: yaml['type'])
    probe.path = yaml['path'] || '/' if probe.http?
    probe.port = yaml['port'] if probe.http? || probe.tcp?
    probe.command = yaml['command'] if probe.cmd?
    SETTINGS.each_key { |name| probe[name] = yaml[name].nil? ? defaults[name] : yaml[name] }
    probe
  end

  def self.validate(kind, yaml)
    raise_bad_configuration "probe #{kind} must be a section with a type" unless yaml.respond_to?(:key?)

    validate_type(kind, yaml)
    validate_settings(kind, yaml)
    true
  end

  def self.validate_type(kind, yaml)
    raise_bad_configuration "probe #{kind} type must be #{TYPES.join(', ')}" unless TYPES.include?(yaml['type'].to_s)
    case yaml['type']
    when 'cmd' then validate_command(kind, yaml)
    else validate_port(kind, yaml)
    end
  end

  def self.validate_command(kind, yaml)
    raise_bad_configuration "probe #{kind} command is required for a cmd probe" if yaml['command'].to_s.strip.empty?
  end

  # http and tcp probes
  def self.validate_port(kind, yaml)
    port = yaml['port']
    raise_bad_configuration "probe #{kind} port must be between 1 and 65535" unless port.is_a?(Integer) && port.between?(1, 65_535)
    return if yaml['type'] != 'http' || yaml['path'].nil? || yaml['path'].to_s.start_with?('/')

    raise_bad_configuration "probe #{kind} path must start with /"
  end

  def self.validate_settings(kind, yaml, prefix = '')
    SETTINGS.each do |name, minimum|
      value = yaml[name]
      next if value.nil?

      raise_bad_configuration "probe #{kind} #{prefix}#{name} must be an integer >= #{minimum}" unless value.is_a?(Integer) && value >= minimum
    end
  end

  private_class_method :validate_type, :validate_command, :validate_port, :validate_settings

  def http?
    probe_type == 'http'
  end

  def tcp?
    probe_type == 'tcp'
  end

  def cmd?
    probe_type == 'cmd'
  end

  def to_h
    hash = { 'type' => probe_type }
    hash.merge!('port' => port, 'path' => path) if http?
    hash['port'] = port if tcp?
    hash['command'] = command if cmd?
    SETTINGS.each_key { |name| hash[name] = self[name] }
    hash
  end
end
