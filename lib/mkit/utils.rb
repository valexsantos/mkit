require 'erb'
require 'mkit/config/config'
require 'mkit/exceptions'
module MKIt
  module Utils
    module_function

    MKIT_CRT = 'mkit.crt'
    MKIT_KEY = 'mkit.key'
    MKIT_PEM = 'mkit.pem'

    DEFAULT_NAME = 'mkit'
    # an interface name has 15 characters at most; "v<name><n>" (n up to 3 digits) and "<name>0" must fit it
    NAME_FORMAT = /\A[a-z][a-z0-9]{0,7}\z/

    # What names this MKIt on the machine: `mkit.name` of the configuration, "mkit" without it. It is the name of the
    # pool, of the interface (`<name>0`), of the interfaces of the services (`v<name><n>`) and the network of the pods
    # that do not ask for another one.
    def me
      name = MKIt::Config.setting('name')
      return DEFAULT_NAME if name.nil?
      return name if name.is_a?(String) && name.match?(NAME_FORMAT)

      raise MKIt::InvalidConfigurationException,
            "MKIt :: Invalid Configuration :: mkit.name must be 1 to 8 lowercase letters or digits, starting with a letter, not #{name.inspect}"
    end

    def log
      Console.logger
    end

    def root
      File.expand_path("../../..", __FILE__)
    end

    def set_config_dir(config_dir)
      @config_dir = config_dir
    end

    def config_dir
      @config_dir.nil? ? "#{self.root}/config" : @config_dir
    end

    def proxy_cert
      "#{config_dir}/#{MKIT_PEM}"
    end

    def load_db_config(db_config_dir = self.config_dir)
      self.log.info "loading database configurations from '#{config_dir}'..."
      YAML::load(ERB.new(IO.read("#{db_config_dir}/database.yml")).result)
    end

    def db_config_to_uri(env = MKIt::Config.mkit.dig('database', 'env'))
      config = self.load_db_config[env]

      if config["username"] || config["password"]
        user_info = [ config["username"], config["password"] ].join(":")
      else
        user_info = nil
      end
      URI::Generic.new(config["adapter"],user_info,
                       config["hostname"] || "localhost",
                       config["port"],
                       nil,
                       "/#{config["database"]}",
                       nil,
                       nil,
                       nil).to_s
    end
  end
end

