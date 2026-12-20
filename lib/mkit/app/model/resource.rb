# frozen_string_literal: true

require 'mkit/quantity'

class Resource < ActiveRecord::Base
  LIMITS = %w[cpu memory memory_swap].freeze
  REQUESTS = %w[cpu memory].freeze

  belongs_to :service

  def self.create(yaml)
    resource = Resource.new
    if yaml.nil?
      resource.max_replicas = 1
      resource.min_replicas = 1
    else
      validate(yaml)
      if yaml["min_replicas"]
        resource.min_replicas = yaml["min_replicas"]
      else
        resource.min_replicas = 1
      end
      if yaml["max_replicas"]
        resource.max_replicas = yaml["max_replicas"]
      else
        resource.max_replicas = resource.min_replicas
      end
      resource.cpu_limits = yaml["limits"]["cpu"] if yaml["limits"] && yaml["limits"]["cpu"]
      resource.memory_limits = yaml["limits"]["memory"] if yaml["limits"] && yaml["limits"]["memory"]
      resource.memory_swap_limits = yaml["limits"]["memory_swap"] if yaml["limits"] && yaml["limits"]["memory_swap"]
      resource.cpu_requests = yaml["requests"]["cpu"] if yaml["requests"] && yaml["requests"]["cpu"]
      resource.memory_requests = yaml["requests"]["memory"] if yaml["requests"] && yaml["requests"]["memory"]
    end
    resource
  end

  # a number of replicas asked for at runtime (`mkit scale`): a whole number, 1 or more (to stop a service, stop it)
  def self.replicas(value)
    whole_number(value, 'replicas')
  end

  # what `mkit scale <replicas> [max_replicas]` asks for: [replicas, max_replicas] (max_replicas nil when it was not given)
  def self.scale_range(replicas, max_replicas = nil)
    min = replicas(replicas)
    return [min, nil] if max_replicas.nil? || max_replicas.to_s.empty?

    max = whole_number(max_replicas, 'max_replicas')
    raise_bad_configuration "max_replicas (#{max}) must be bigger or equal than the replicas asked (#{min})" if max < min

    [min, max]
  end

  def self.whole_number(value, name)
    number = value.is_a?(Integer) ? value : Integer(value.to_s, exception: false)
    raise_bad_configuration "#{name} must be a whole number, 1 or more" unless number && number >= 1

    number
  end
  private_class_method :whole_number

  def self.validate(yaml)
    unless yaml.nil?
      raise_bad_configuration "resource min_replicas must be bigger or equal than 1" if yaml["min_replicas"] && yaml["min_replicas"] < 1
      raise_bad_configuration "resource max_replicas must be bigger or equal than 1" if yaml["max_replicas"] && yaml["max_replicas"] < 1
      if yaml["min_replicas"] && yaml["max_replicas"]
        raise_bad_configuration "resource max_replicas must be bigger or equal than min_replicas" if yaml["min_replicas"] > yaml["max_replicas"]
      end
    end
    validate_amounts(yaml, 'limits', LIMITS)
    validate_amounts(yaml, 'requests', REQUESTS)
    validate_requests_within_limits(yaml)
    true
  end

  # the amounts of one section (limits, requests): a map, of the keys it knows, each one an amount of its kind
  def self.validate_amounts(yaml, section, names)
    return if yaml.nil? || yaml[section].nil?

    amounts = yaml[section]
    raise_bad_configuration "resource #{section} must be a map (#{names.join(', ')})" unless amounts.is_a?(Hash)

    unknown = amounts.keys.map(&:to_s) - names
    raise_bad_configuration "resource #{section} has an unknown key '#{unknown.first}' (#{names.join(', ')})" if unknown.any?

    names.each do |name|
      value = amounts[name]
      next if value.nil? || amount_of(name, value)

      raise_bad_configuration "resource #{name} #{section} must match #{format_of(name)}"
    end
  end

  def self.amount_of(name, value)
    name == 'cpu' ? MKIt::Quantity.cpu?(value) : MKIt::Quantity.memory?(value)
  end

  def self.format_of(name)
    name == 'cpu' ? "'\\d+m'" : "'\\d+m', '\\d+Mi' or '\\d+Gi'"
  end

  # a request is what the service needs, a limit is what it may not pass: a request above its limit makes no sense
  def self.validate_requests_within_limits(yaml)
    return if yaml.nil? || yaml['limits'].nil? || yaml['requests'].nil?

    { 'cpu' => MKIt::Quantity.method(:millicores), 'memory' => MKIt::Quantity.method(:mebibytes) }.each do |name, amount|
      request = yaml['requests'][name]
      limit = yaml['limits'][name]
      next if request.nil? || limit.nil?

      raise_bad_configuration "resource #{name} requests must be less or equal than its limits" if amount.call(request) > amount.call(limit)
    end
  end
  private_class_method :validate_amounts, :amount_of, :format_of, :validate_requests_within_limits

  # `replicas` is the new min_replicas (the pods the service has, and the least an autoscaler may leave it). The max
  # stays where it was, unless it is below the new min: then it goes up to it. A max may be given with it.
  def scale(replicas, max_replicas = nil)
    update!(min_replicas: replicas, max_replicas: max_replicas || [self.max_replicas, replicas].max)
  end

  def to_h(options = {})
    hash = {
      min_replicas: self.min_replicas,
      max_replicas: self.max_replicas
    }
    if self.cpu_limits || self.memory_limits || self.memory_swap_limits
      hash[:limits] = {}
      hash[:limits][:cpu] = self.cpu_limits if self.cpu_limits
      hash[:limits][:memory] = self.memory_limits if self.memory_limits
      hash[:limits][:memory_swap] = self.memory_swap_limits if self.memory_swap_limits
    end
    if self.cpu_requests || self.memory_requests
      hash[:requests] = {}
      hash[:requests][:cpu] = self.cpu_requests if self.cpu_requests
      hash[:requests][:memory] = self.memory_requests if self.memory_requests
    end
    hash.remove_symbols_from_keys
  end
end
