# frozen_string_literal: true

require 'yaml'

module MKIt
  module Config
    # The keys of mkit_config.yml that an environment variable may set, as a tree.
    #   Hash   a section
    #   :text  a key whose value is a string, whatever it looks like (a name, a path, a command)
    #   :leaf  a key whose value is read as YAML (a number, a boolean, a list)
    #   :list  `clients`: comma separated ids
    #   :free  a map whose keys are free text (pod.environment)
    #   :steps workflow.steps: the names come from the workflow definitions
    #   :vaults vault: a map of vaults (free names), each with the fields of VAULT_FIELDS
    # A new key of the configuration needs an entry here (a spec checks config/mkit_config.yml).
    KEYS = {
      'name' => :text,
      'my_network' => { 'ip' => :text },
      'haproxy' => {
        'config_dir' => :text,
        'ctrl' => %w[start stop reload restart status bin].to_h { |key| [key, :text] }
      },
      'container' => { 'runtime' => :text, 'socket' => :text },
      'database' => { 'env' => :text },
      'watchdog' => {
        'tick' => :leaf, 'backoff_base' => :leaf, 'backoff_max' => :leaf, 'stable_after' => :leaf,
        'probes' => %w[interval timeout failure_threshold success_threshold initial_delay].to_h { |key| [key, :leaf] }
      },
      'workflow' => {
        'retention_days' => :leaf, 'timer_interval' => :leaf, 'ready_timeout' => :leaf,
        'defaults' => { 'retries' => :leaf, 'backoff' => :leaf },
        'steps' => :steps
      },
      'jobs' => { 'interval' => :leaf, 'threads' => :leaf },
      'collector' => { 'interval' => :leaf, 'window' => :leaf, 'rate_window' => :leaf },
      'hpa' => { 'interval' => :leaf, 'tolerance' => :leaf, 'warmup' => :leaf },
      'pod' => { 'drain_seconds' => :leaf, 'termination_grace_seconds' => :leaf, 'environment' => :free },
      'tls' => { 'names' => :leaf, 'validity_days' => :leaf },
      'vault' => :vaults,
      'clients' => :list
    }.freeze

    # the fields of a vault of the `vault` section: the kind of value each one holds
    VAULT_FIELDS = { 'address' => :text, 'kv_version' => :leaf, 'token' => :text, 'token_file' => :text,
                     'ca_file' => :text, 'timeout' => :leaf, 'insecure' => :leaf }.freeze

    # The MKIT_* variables of the environment as the hash they stand for in the `mkit` section of the file:
    # MKIT_MY_NETWORK_IP=10.1.0.1 is { 'my_network' => { 'ip' => '10.1.0.1' } }.
    #
    # `_` is the separator and part of the names, so a variable is cut into known keys; exactly one way to do it is
    # taken. A variable with none, or with more than one, is left out and named in #warnings: it is never guessed.
    class Env
      PREFIX = 'MKIT_'
      STEP_SETTINGS = [['retries'], ['backoff']].freeze

      # { workflow name => [step names] } of workflow definition classes, for the `steps:` argument
      def self.steps_of(definitions)
        definitions.reject { |definition| definition.workflow_name.nil? }
                   .to_h { |definition| [definition.workflow_name, definition.steps.map { |step| step.name.to_s }] }
      end

      attr_reader :warnings

      # steps: { workflow name => [step names] } for workflow.steps (see Config)
      def initialize(environ = ENV, keys: KEYS, steps: {})
        @keys = keys
        @steps = steps
        @overrides = {}
        @warnings = []
        environ.each { |name, value| read(name, value.to_s) if name.start_with?(PREFIX) }
      end

      def to_h
        @overrides
      end

      private

      def read(name, value)
        return if value.strip.empty?

        readings = readings(name.delete_prefix(PREFIX).split('_'), @keys, [])
        case readings.size
        when 1 then store(*readings.first, value)
        when 0 then @warnings << "#{name} is ignored: it is not a key of mkit_config.yml"
        else @warnings << "#{name} is ignored: it is ambiguous (#{names_of(readings)})"
        end
      end

      # every way of cutting the segments into the keys of the tree: [[path, kind], ...]
      def readings(segments, tree, path)
        (1..segments.size).flat_map do |size|
          key = segments.first(size).join('_').downcase
          tree.key?(key) ? descend(tree[key], segments.drop(size), path + [key]) : []
        end
      end

      def names_of(readings)
        readings.map { |path, _| path.join('.') }.join(' or ')
      end

      # a section, a free map and workflow.steps hold keys; the others are the value
      def holder?(node)
        node.is_a?(Hash) || %i[free steps vaults].include?(node)
      end

      def descend(node, rest, path)
        holder = holder?(node)
        return holder ? [] : [[path, node]] if rest.empty?
        return [] unless holder

        case node
        when Hash then readings(rest, node, path)
        when :free then [[path + [rest.join('_')], :text]]
        when :vaults then vault_readings(rest.map(&:downcase), path)
        else step_readings(rest.map(&:downcase), path)
        end
      end

      # vault.<name>.<field>: the field is the end of the variable (it may have a `_`), the rest is the name of the vault
      def vault_readings(rest, path)
        VAULT_FIELDS.filter_map do |field, kind|
          words = field.split('_')
          next if rest.size <= words.size || rest.last(words.size) != words

          [path + [rest.first(rest.size - words.size).join('_'), field], kind]
        end
      end

      # workflow.steps.<workflow>.<step>.<retries|backoff>, the workflows and their steps given at the start
      def step_readings(rest, path)
        @steps.flat_map do |workflow, steps|
          steps.filter_map do |step|
            wanted = workflow.split('_') + step.to_s.split('_')
            setting = rest.drop(wanted.size)
            next unless rest.first(wanted.size) == wanted && STEP_SETTINGS.include?(setting)

            [path + [workflow, step.to_s, setting.first], :leaf]
          end
        end
      end

      def store(path, kind, value)
        parsed = parse(kind, value)
        return if parsed.nil?

        @overrides = deep_merge(@overrides, path.reverse.inject(parsed) { |inner, key| { key => inner } })
      end

      def parse(kind, value)
        case kind
        when :list then ids(value)
        when :leaf then yaml(value)
        else value
        end
      end

      def ids(value)
        list = value.split(',').map(&:strip).reject(&:empty?).map { |id| { 'id' => id } }
        list unless list.empty?
      end

      # a number, a boolean or a list; anything else (a map, nothing, what is not YAML) stays as it was written
      def yaml(value)
        parsed = YAML.safe_load(value)
        parsed.nil? || parsed.is_a?(Hash) ? value : parsed
      rescue Psych::Exception
        value
      end

      def deep_merge(base, other)
        base.merge(other) do |_key, left, right|
          left.is_a?(Hash) && right.is_a?(Hash) ? deep_merge(left, right) : right
        end
      end
    end
  end
end
