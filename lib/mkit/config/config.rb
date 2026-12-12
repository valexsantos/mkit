require 'yaml'
require 'mkit/config/env'
#
# MKIt::Config.load_yml!('samples/mkit.yml')
# MKIt::Config.mkit.dig('haproxy', 'config_dir')
#
# What the file says is overlaid with the MKIT_* variables of the environment (see Config::Env): environment > file >
# defaults of the code. The environment is read once, when the file is loaded; the file is read again where it may
# change while the daemon runs (`fresh_section`).
module MKIt
  module Config
    extend self

    def load_yml!(path, env: ENV)
      @config_file = path
      @config = YAML.load(File.new(path).read)
      @env = Env.new(env, steps: workflow_steps)
      @config
    end

    def config_file
      @config_file
    end

    # the `mkit` section of the configuration, a hash with string keys
    def mkit
      overlay(@config&.dig('mkit') || {})
    end

    # a plain value of the `mkit` section (nil when neither the file nor the environment has it)
    def setting(key)
      mkit[key]
    end

    # one section of `mkit` ({} when there is none, or no file was loaded)
    def section(name)
      mkit[name] || {}
    end

    # the same section as the file has it now, for what may change while the daemon runs (like `clients`)
    def fresh_section(name)
      return section(name) unless config_file && File.exist?(config_file)

      overlay((YAML.load_file(config_file) || {}).dig('mkit') || {})[name] || {}
    end

    # the ids of the clients that may use this server, as of now: no id for an entry without one
    def client_ids
      clients = fresh_section('clients')
      return [] unless clients.is_a?(Array)

      clients.filter_map { |client| client['id'] if client.is_a?(Hash) }.reject { |id| id.to_s.empty? }
    end

    # what was wrong with the MKIT_* variables of the last load (a variable that is not a key, or is ambiguous)
    def warnings
      @env ? @env.warnings : []
    end

    private

    def overlay(from_file)
      return from_file unless @env

      deep_merge(from_file, @env.to_h)
    end

    def deep_merge(base, other)
      base.merge(other) { |_key, left, right| left.is_a?(Hash) && right.is_a?(Hash) ? deep_merge(left, right) : right }
    end

    # the workflows and their steps, for MKIT_WORKFLOW_STEPS_* (none while the workflows are not loaded)
    def workflow_steps
      return {} unless defined?(MKIt::Workflow::Definition)

      Env.steps_of(MKIt::Workflow::Definition.subclasses)
    end
  end
end
