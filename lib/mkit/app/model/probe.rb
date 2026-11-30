# frozen_string_literal: true

# An optional health check of a service, run against each of its pods by the watchdog.
#  - liveness:  the container is working; when it keeps failing the container is restarted
#  - readiness: the container can take traffic; while it fails the pod stays out of the proxy
class Probe < ActiveRecord::Base
  KINDS = %w[liveness readiness].freeze
  TYPES = %w[http cmd].freeze
  SETTINGS = { 'interval' => 1, 'timeout' => 1, 'failure_threshold' => 1, 'success_threshold' => 1,
               'initial_delay' => 0 }.freeze

  belongs_to :service

  # { 'liveness' => {...}, 'readiness' => {...} } (the `probes` section of a service), nil without it
  def self.build_all(yaml)
    return [] if yaml.nil?

    yaml.map do |kind, config|
      raise_bad_configuration "probe #{kind} is unknown, use #{KINDS.join(' or ')}" unless KINDS.include?(kind.to_s)

      build(kind.to_s, config)
    end
  end

  def self.build(kind, yaml)
    validate(kind, yaml)
    probe = new(kind: kind, probe_type: yaml['type'])
    probe.path = yaml['path'] || '/' if probe.http?
    probe.port = yaml['port'] if probe.http?
    probe.command = yaml['command'] if probe.cmd?
    SETTINGS.each_key { |name| probe[name] = yaml[name] unless yaml[name].nil? }
    probe
  end

  def self.validate(kind, yaml)
    raise_bad_configuration "probe #{kind} must be a section with a type" unless yaml.respond_to?(:key?)

    validate_type(kind, yaml)
    validate_settings(kind, yaml)
    true
  end

  def self.validate_type(kind, yaml)
    raise_bad_configuration "probe #{kind} type must be http or cmd" unless TYPES.include?(yaml['type'].to_s)
    if yaml['type'] == 'http'
      validate_http(kind, yaml)
    elsif yaml['command'].to_s.strip.empty?
      raise_bad_configuration "probe #{kind} command is required for a cmd probe"
    end
  end

  def self.validate_http(kind, yaml)
    port = yaml['port']
    raise_bad_configuration "probe #{kind} port must be between 1 and 65535" unless port.is_a?(Integer) && port.between?(1, 65_535)
    raise_bad_configuration "probe #{kind} path must start with /" unless yaml['path'].nil? || yaml['path'].to_s.start_with?('/')
  end

  def self.validate_settings(kind, yaml)
    SETTINGS.each do |name, minimum|
      value = yaml[name]
      next if value.nil?

      raise_bad_configuration "probe #{kind} #{name} must be an integer >= #{minimum}" unless value.is_a?(Integer) && value >= minimum
    end
  end

  private_class_method :validate_type, :validate_http, :validate_settings

  def http?
    probe_type == 'http'
  end

  def cmd?
    probe_type == 'cmd'
  end

  def to_h
    hash = { 'type' => probe_type }
    hash.merge!('port' => port, 'path' => path) if http?
    hash['command'] = command if cmd?
    SETTINGS.each_key { |name| hash[name] = self[name] }
    hash
  end
end
