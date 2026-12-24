# frozen_string_literal: true

require 'rubygems'
# before json: a plain require activates the newest json installed, and then the one of the Gemfile is refused
require 'bundler/setup'
require 'json'
require 'yaml'
require 'optparse'
require 'timeout'
require 'net/http'
require 'sinatra/base'
require 'mkit/config/environment'
require 'mkit/app/mkit_server'
require 'mkit/config/load_default_configs'
require 'mkit/config/permissions'
require_relative 'mkit/version'
require_relative 'mkit/mkit_interface'
require_relative 'mkit/mkit_dns'
require 'mkit/container/registry'
require_relative 'mkit/pods/container_listener'
require_relative 'mkit/runtime_health'
require_relative 'mkit/watchdog/monitor'
require_relative 'mkit/watchdog/supervisor'
require_relative 'mkit/workflow/engine'
require_relative 'mkit/workflow/timer'
require_relative 'mkit/workflow/janitor'
require_relative 'mkit/workflow/pod_workflows'
require 'mkit/app/helpers/haproxy'
require 'mkit/app/controllers/services_controller'
require 'mkit/app/controllers/mkitjobs_controller'
require 'mkit/app/controllers/mkit_controller'
require 'mkit/app/controllers/vault_controller'
require 'mkit/app/controllers/api_controller'
require 'mkit/ui_middleware'
require 'mkit/mkit_interface'
require 'mkit/mkit_dns'
require 'mkit/database'
require 'mkit/job_manager'
require 'mkit/job_janitor'
require 'mkit/collector'
require 'mkit/autoscaler'
require 'mkit/workers/worker_manager'
require 'mkit/sagas/saga_manager'
require 'mkit/app/helpers/haproxy'
require 'active_record/tasks/database_tasks'
require 'mkit/utils'
require 'mkit/ssl/easy_ssl'

MKItLogger = Console.logger

module MKIt
  class Error < StandardError; end
  include ActiveRecord::Tasks

  System = Dry::Container.new

  def self.configure(options:)
    @root = MKIt::Utils.root
    @options = options
    MKItLogger.debug!
    #
    # config dir
    @config_dir = if ENV['RACK_ENV'] != 'development'
                    @options[:config_dir].nil? ? '/etc/mkit' : @options[:config_dir]
                  else
                    @options[:config_dir].nil? ? "#{@root}/config" : @options[:config_dir]
                  end
    MKIt::Utils.set_config_dir(@config_dir)
    # defaults
    @bind = options[:bind] ||= 'localhost'
    @port = options[:port] ||= 4567
    @ssl = options[:ssl].nil? ? true : options[:ssl] && true
    @verify_peer = options[:verify_peer].nil? ? false : options[:verify_peer] && true
    @cert_chain_file = options[:cert_chain_file] ||= "#{@config_dir}/#{MKIt::Utils::MKIT_CRT}"
    @private_key_file = options[:private_key_file] ||= "#{@config_dir}/#{MKIt::Utils::MKIT_KEY}"

    # create dirs (the configuration of a user's own directory, not the one inside the gem when it is a development run)
    managed_config = ENV['RACK_ENV'] != 'development' || !options[:config_dir].nil?
    if managed_config
      check_config_files = false
      unless File.exist?(@config_dir)
        MKIt::Config::Permissions.create_dir(@config_dir)
        check_config_files = true
      end
      FileUtils.mkdir_p('/var/lib/mkitd') unless File.exist?('/var/lib/mkitd')
      unless File.exist?("#{@config_dir}/mkit_config.yml")
        FileUtils.cp("#{@root}/config/mkit_config.yml", @config_dir)
        MKIt::Config::Permissions.restrict("#{@config_dir}/mkit_config.yml") # it has the ids of the clients
      end
      FileUtils.cp("#{@root}/config/database.yml", @config_dir) unless File.exist?("#{@config_dir}/database.yml")
      FileUtils.cp("#{@root}/config/mkitd_config.sh", @config_dir) unless File.exist?("#{@config_dir}/mkitd_config.sh")
      if check_config_files
        MKItLogger.info "Configuration files copied to #{@config_dir}. Please check it and restart."
        exit
      end
    end

    # load configuration
    MKIt::Initializers.load_my_configuration
    MKIt::Container::Registry.configure_from(MKIt::Config.mkit)
    # cert
    MKIt::EasySSL.create_self_certificate(@config_dir, names: MKIt::EasySSL.names(MKIt::Config.mkit),
                                                       validity_days: MKIt::EasySSL.validity_days(MKIt::Config.mkit))
    MKIt::EasySSL.warn_about(@config_dir, MKItLogger)
    MKIt::Config::Permissions.warn_about(@config_dir, MKItLogger) if managed_config
    #
    # run config based tasks
    FileUtils.mkdir_p(MKIt::Config.mkit.dig('haproxy', 'config_dir'))
    # ...haproxy defaults file
    if MKIt::HAProxy.install_defaults(from: "#{MKIt::Utils.root}/lib/mkit/app/templates/haproxy/0000_defaults.cfg") == :replaced
      MKItLogger.warn('the HAProxy defaults file was from an older MKIt: it was replaced, the old one is 0000_defaults.cfg.previous')
    end
    #
    #  conn = { adapter: "sqlite3", database: ":memory:" }
    #  ActiveRecord::Base.establish_connection(conn)
    #  include ActiveRecord::Tasks
    #  DatabaseTasks.database_configuration = YAML.load_file('my_database_config.yml')
    #  DatabaseTasks.db_dir = 'db'
    #
    DatabaseTasks.database_configuration = MKIt::Utils.load_db_config
    DatabaseTasks.env = MKIt::Config.mkit.dig('database', 'env')
    DatabaseTasks.migrations_paths = ["#{@root}/db/migrate"]
    DatabaseTasks.db_dir = 'db'
    DatabaseTasks.root = @root
  end

  def self.options(server)
    if @ssl
      ssl_options = {
        private_key_file:  @private_key_file,
        cert_chain_file: @cert_chain_file,
        verify_peer: @verify_peer
      }
      server.ssl = true
      server.ssl_options = ssl_options
    end
    server.backend.port = @port
    server.backend.host = @bind
  end

  def self.establish_db_connection
    db_config = DatabaseTasks.database_configuration[DatabaseTasks.env]
    MKIt::Database.ensure_directory(db_config)
    ActiveRecord::Base.establish_connection(MKIt::Database.connection_config(db_config))
    ActiveRecord::Base.connection.migration_context.migrations_paths.clear
    ActiveRecord::Base.connection.migration_context.migrations_paths << "#{@root}/db/migrate"
    MKItLogger.debug "database_tasks migration paths     #{DatabaseTasks.migrations_paths}"
    MKItLogger.debug "active_record_base migration_paths #{ActiveRecord::Base.connection.migration_context.migrations_paths.inspect}"
    MKItLogger.debug "active_record_base configurations  #{ActiveRecord::Base.configurations.inspect}"
    MKItLogger.debug "active_record_base conn_db_config  #{ActiveRecord::Base.connection_db_config.inspect}"
  end

  def self.migrate
    if ActiveRecord::Base.connection.migration_context.needs_migration?
      ActiveRecord::Base.connection.migration_context.migrate
    end
  end

  def self.restore_operation
    MKItLogger.info 'restoring operations...'
    # create interfaces of deployed apps  otherwise haproxy won't start
    Service.all.each do |srv|
      begin
        srv.deploy_network
        srv.update_status!
      rescue => e
        MKItLogger.warn "Error restoring service #{srv.name}: #{e.message}"
      end
    end
    # the configs of the services take the defaults of MKIt (`from mkit-http`): the ones from an older MKIt are written again
    Service.all.select(&:lease).each do |srv|
      next unless MKIt::HAProxy.older_config?(srv.proxy_filename)

      MKItLogger.info "writing the HAProxy config of #{srv.name} again: it is from an older MKIt"
      MkitJob.publish(topic: :update_proxy_config, service_id: srv.id)
    end
    # a config without its service binds an address that will not come up, and HAProxy would not start
    MKIt::HAProxy.remove_orphan_configs(keep: Service.all.select(&:lease).map(&:proxy_filename)).each do |f|
      MKItLogger.warn "removed the HAProxy config #{f}: no service owns it"
    end
    # daemontools would eventually start haproxy; systemd does not.
    # so, restart here.
    Thread.new do
      begin
        MKItLogger.debug 'restarting proxy...'
        MKIt::HAProxy.stop
        sleep 10
        MKIt::HAProxy.restart
        MKItLogger.debug 'restarting proxy done.'
      rescue => e
        MKItLogger.error "Error in restart_proxy thread: #{e.message}"
      end
    end
  end

  def self.startup(options: {})
    configure(options: options)
    establish_db_connection
    migrate

    MKIt::Initializers.load_default_configs
    MKIt::Interface.up

    System.register(:job_manager, memoize: true) do
      MKIt::JobManager.new(ready: -> { System[:runtime_health].reconciled? },
                           on_runtime_down: -> { System[:runtime_health].ticker.wake })
    end
    System.register(:job_janitor, memoize: true) do
      MKIt::JobJanitor.new(manager: System[:job_manager])
    end
    System.register(:collector, memoize: true) do
      MKIt::Collector.new(containers: MKIt::Collector::RuntimeContainers.new)
    end
    System.register(:autoscaler, memoize: true) do
      MKIt::Autoscaler.new(collector: System[:collector], ready: -> { System[:runtime_health].reconciled? })
    end
    System.register(:dns_stats, memoize: true) { MKIt::DnsStats.new }
    System.register(:mkit_dns, memoize: true) do
      Thread.new do
        dns = MKIt::DNS.new
        dns.run
      end
    end
    System.register(:runtime_health, memoize: true) do
      MKIt::RuntimeHealth.new(probe: -> { MKIt::Container::Registry.api.system.ping })
    end
    System.register(:container_listener, memoize: true) do
      MKIt::ContainerListener.new(runtime: System[:runtime_health])
    end
    System.register(:watchdog, memoize: true) do
      MKIt::Watchdog::Monitor.new(ready: -> { System[:runtime_health].reconciled? },
                                  runtime_answers: -> { System[:runtime_health].answers? })
    end
    System.register(:supervisor, memoize: true) do
      MKIt::Watchdog::Supervisor.new(ready: -> { System[:runtime_health].reconciled? })
    end
    System.register(:workflow_engine, memoize: true) do
      MKIt::Workflow::Engine.new(definitions: [MKIt::Workflow::CreatePodWorkflow.new,
                                               MKIt::Workflow::DestroyPodWorkflow.new,
                                               MKIt::Workflow::ReplacePodWorkflow.new,
                                               MKIt::Workflow::RetirePodWorkflow.new])
    end
    System.register(:workflow_timer, memoize: true) do
      MKIt::Workflow::Timer.new(engine: System[:workflow_engine],
                                interval: MKIt::Workflow.settings.dig('timer_interval'),
                                ready: -> { System[:runtime_health].reconciled? })
    end
    System.register(:workflow_janitor, memoize: true) do
      MKIt::Workflow::Janitor.new(retention: MKIt::Workflow.settings.dig('retention_days') * 24 * 3600)
    end

    # register workers
    WorkerManager.register_workers
    SagaManager.register_workers
    System[:job_manager].start
    System[:job_janitor].start
    System[:collector].start
    System[:autoscaler].start
    System[:container_listener].start # listens to the runtime health before it starts probing
    System[:runtime_health].start
    System[:watchdog].start
    System[:supervisor].start
    System[:workflow_timer].start
    System[:workflow_janitor].start
    # the workflows that were running when the daemon stopped go on in the job thread
    System[:workflow_engine].resume_all
    System[:mkit_dns].run
    restore_operation
    MKItLogger.info 'MKIt is up and running!'
  end
end
