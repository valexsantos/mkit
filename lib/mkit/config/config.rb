require 'yaml'
#
# MKIt::Config.load_yml!('samples/mkit.yml')
# MKIt::Config.mkit.dig('haproxy', 'config_dir')
module MKIt
  module Config
    extend self

    def load_yml!(path)
      @config_file = path
      @config = YAML.load(File.new(path).read)
    end

    def config_file
      @config_file
    end

    # the `mkit` section of the configuration file, a hash with string keys
    def mkit
      @config['mkit']
    end

    # a plain value of the `mkit` section (nil when the file does not have it, or no file was loaded)
    def setting(key)
      @config && mkit&.dig(key)
    end

    # one section of `mkit` ({} when there is none, or no file was loaded)
    def section(name)
      (@config && mkit&.dig(name)) || {}
    end

    # the same section as the file has it now, for what may change while the daemon runs (like `clients`)
    def fresh_section(name)
      return section(name) unless @config_file && File.exist?(@config_file)

      (YAML.load_file(@config_file) || {}).dig('mkit', name) || {}
    end
  end
end
