require 'monitor'
require 'mkit/app/model/setting'
require 'mkit/config/config'

module MKIt
  module HAProxy
    # All the services share the one HAProxy, and the jobs of different services run together: two commands that
    # start, stop or reload it must not overlap (the second would find it half way through the first).
    CONTROL = Monitor.new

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

    def delete_config_file(filename:)
      begin
        File.delete("#{MKIt::Config.mkit.dig('haproxy', 'config_dir')}/#{filename}")
      rescue => e
        puts e
      end
    end
  end
end
