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
  end
end
