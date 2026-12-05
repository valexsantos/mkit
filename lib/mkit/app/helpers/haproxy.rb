require 'monitor'
require 'mkit/app/model/setting'
require 'mkit/config/config'

module MKIt
  module HAProxy
    # All the services share the one HAProxy, and the jobs of different services run together: two commands that
    # start, stop or reload it must not overlap (the second would find it half way through the first).
    CONTROL = Monitor.new
    # the defaults file is not a service's: it has no address to bind
    DEFAULTS_FILE = '0000_defaults.cfg'

    module_function

    def start
      CONTROL.synchronize { %x{#{MKIt::Config.mkit.dig('haproxy', 'ctrl', 'start')}} }
    end

    def stop
      CONTROL.synchronize { %x{#{MKIt::Config.mkit.dig('haproxy', 'ctrl', 'stop')}} }
    end

    def restart
      CONTROL.synchronize do
        stop
        start
      end
    end

    def status
      %x{#{MKIt::Config.mkit.dig('haproxy', 'ctrl', 'status')}}
    end

    def reload
      CONTROL.synchronize { %x{#{MKIt::Config.mkit.dig('haproxy', 'ctrl', 'reload')}} }
    end

    def create_config_file(filename:, data:)
      File.write("#{MKIt::Config.mkit.dig('haproxy', 'config_dir')}/#{filename}", data)
    end

    # Removes the configs of services that no longer exist (the database was lost or recreated, the service removed while
    # mkitd was down): each one binds an address nobody brings up, and HAProxy refuses to start with it. Returns the
    # names it removed.
    def remove_orphan_configs(keep:)
      dir = MKIt::Config.mkit.dig('haproxy', 'config_dir')
      orphans = Dir.children(dir).select { |f| f.end_with?('.cfg') && f != DEFAULTS_FILE && !keep.include?(f) }
      orphans.each { |f| delete_config_file(filename: f) }
    end

    def delete_config_file(filename:)
      begin
        File.delete("#{MKIt::Config.mkit.dig('haproxy', 'config_dir')}/#{filename}")
      rescue => e
        puts e
      end
    end
  end
end
