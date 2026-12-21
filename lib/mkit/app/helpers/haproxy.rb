require 'monitor'
require 'fileutils'
require 'mkit/app/model/setting'
require 'mkit/config/config'

module MKIt
  module HAProxy
    # All the services share the one HAProxy, and the jobs of different services run together: two commands that
    # start, stop or reload it must not overlap (the second would find it half way through the first).
    CONTROL = Monitor.new
    # the defaults file is not a service's: it has no address to bind
    DEFAULTS_FILE = '0000_defaults.cfg'
    # what the defaults file must have for the configs of the services to load (they say `from mkit-http` or `from mkit-tcp`)
    DEFAULTS_MARKER = 'defaults mkit-http'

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

    # Puts the defaults file in the config dir: one that is not there is installed; one that has the defaults of MKIt is
    # kept (it may be tuned); one from before them is replaced, and kept next to it as .previous (HAProxy only reads *.cfg).
    # Returns :installed, :kept or :replaced.
    def install_defaults(from:)
      target = "#{MKIt::Config.mkit.dig('haproxy', 'config_dir')}/#{DEFAULTS_FILE}"
      status = :installed
      if File.exist?(target)
        return :kept if File.read(target).include?(DEFAULTS_MARKER)

        FileUtils.mv(target, "#{target}.previous")
        status = :replaced
      end
      FileUtils.cp(from, target)
      status
    end

    # true for a service config written by a MKIt from before the defaults file (it does not say `from mkit-http` or
    # `from mkit-tcp`): the service has to be written again
    def older_config?(filename)
      path = "#{MKIt::Config.mkit.dig('haproxy', 'config_dir')}/#{filename}"
      File.exist?(path) && !File.read(path).match?(/ from mkit-(http|tcp)$/)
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
