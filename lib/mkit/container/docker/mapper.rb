# frozen_string_literal: true

require 'time'
require 'mkit/container/info'
require 'mkit/container/models'
require 'mkit/container/event'

module MKIt
  module Container
    module Docker
      # Translates Docker Engine API payloads to the runtime neutral value objects.
      module Mapper
        module_function

        # container inspect (GET /containers/{id}/json) => Info
        def info(inspect)
          Info.new(
            id: inspect['Id'],
            name: inspect['Name'].to_s.delete_prefix('/'),
            running: inspect.dig('State', 'Running') == true,
            tty: inspect.dig('Config', 'Tty') == true,
            addresses: addresses(inspect),
            exit_code: inspect.dig('State', 'ExitCode'),
            oom_killed: inspect.dig('State', 'OOMKilled') == true,
            error: inspect.dig('State', 'Error')
          )
        end

        # event of GET /events => Event
        def event(payload)
          attributes = payload.dig('Actor', 'Attributes') || {}
          kind = payload['Type'].to_s.to_sym
          Event.new(
            kind: kind,
            action: payload['Action'].to_s.split(':').first.to_s.strip.to_sym,
            container_id: container_id(kind, payload, attributes),
            container_name: kind == :container ? attributes['name'] : nil,
            exit_code: attributes['exitCode']&.to_i
          )
        end

        # GET /containers/json
        def container_summary(payload)
          ContainerSummary.new(
            id: payload['Id'], name: Array(payload['Names']).first.to_s.delete_prefix('/'), image: payload['Image'],
            state: payload['State'], status: payload['Status'], created_at: unix_time(payload['Created']),
            labels: payload['Labels'] || {}, bytes: known(payload['SizeRw'])
          )
        end

        # GET /containers/{id}/stats?stream=false&one-shot=true. The CPU is in nanoseconds. The memory is what
        # `docker stats` shows: the usage without the file cache that is inactive (cgroup v2 `inactive_file`, v1
        # `total_inactive_file`); Podman does not break it down, so it is the usage.
        def stats(payload)
          memory = payload['memory_stats'] || {}
          Stats.new(cpu_seconds: nanoseconds_to_seconds(payload.dig('cpu_stats', 'cpu_usage', 'total_usage')),
                    memory_bytes: working_set(memory), **throttling(payload))
        end

        # What the daemon counted of the CPU quota of the container; none for one without a quota (no periods).
        def throttling(payload)
          data = payload.dig('cpu_stats', 'throttling_data')
          return {} if data.nil? || data['periods'].to_i.zero?

          { periods: data['periods'], throttled_periods: data['throttled_periods'],
            throttled_seconds: nanoseconds_to_seconds(data['throttled_time']) }
        end

        # an item of GET /networks, or GET /networks/{name} (which is the only one that says the containers)
        def network(payload)
          NetworkInfo.new(
            id: payload['Id'], name: payload['Name'], driver: payload['Driver'], scope: payload['Scope'],
            internal: payload['Internal'] == true, subnets: subnets(payload), containers: attached(payload['Containers']),
            created_at: payload['Created'] && Time.parse(payload['Created'])
          )
        end

        def subnets(payload)
          Array(payload.dig('IPAM', 'Config')).map { |c| { 'subnet' => c['Subnet'], 'gateway' => c['Gateway'] } }
        end

        # nil when the runtime did not say; the address without the mask, nil when it has none
        def attached(containers)
          return nil if containers.nil?

          containers.values.map do |c|
            address = c['IPv4Address'].to_s.split('/').first
            { 'name' => c['Name'], 'ip' => address.nil? || address.empty? ? nil : address }
          end
        end

        # GET /images/json (a size of -1 is a size the daemon did not work out)
        def image(payload)
          Image.new(
            id: payload['Id'], tags: Array(payload['RepoTags']), bytes: known(payload['Size']),
            shared_size: known(payload['SharedSize']), containers: known(payload['Containers']),
            created_at: unix_time(payload['Created'])
          )
        end

        # an item of GET /volumes, or of the volumes of GET /system/df (which also have UsageData)
        def volume_info(payload)
          usage = payload['UsageData'] || {}
          VolumeInfo.new(
            name: payload['Name'], driver: payload['Driver'], mountpoint: payload['Mountpoint'],
            bytes: known(usage['Size']), ref_count: known(usage['RefCount']),
            created_at: payload['CreatedAt'] && Time.parse(payload['CreatedAt'])
          )
        end

        # GET /info and GET /version
        def system_info(info, version)
          SystemInfo.new(
            name: info['Name'], version: info['ServerVersion'], api_version: version['ApiVersion'],
            os: info['OperatingSystem'], kernel: info['KernelVersion'], driver: info['Driver'],
            root_dir: info['DockerRootDir'], cpus: info['NCPU'], memory: info['MemTotal'],
            containers_total: info['Containers'], containers_running: info['ContainersRunning'], images: info['Images']
          )
        end

        # GET /system/df. The daemons that report ImageUsage and the like say it already worked out (a number that
        # is zero is not in the answer); the older ones only list the objects.
        def disk_usage(report)
          return disk_usage_from_objects(report) unless report.key?('ImageUsage')

          DiskUsage.new(
            images: category(report['ImageUsage']), containers: category(report['ContainerUsage']),
            volumes: category(report['VolumeUsage']), build_cache: category(report['BuildCacheUsage'])
          )
        end

        def category(usage)
          usage ||= {}
          UsageCategory.new(total: usage['TotalCount'].to_i, active: usage['ActiveCount'].to_i,
                            bytes: usage['TotalSize'].to_i, reclaimable: usage['Reclaimable'].to_i)
        end

        def disk_usage_from_objects(report)
          DiskUsage.new(
            images: objects_usage(report['Images'], 'Size') { |i| i['Containers'].to_i.positive? },
            containers: objects_usage(report['Containers'], 'SizeRw') { |c| c['State'] == 'running' },
            volumes: objects_usage(report['Volumes'], %w[UsageData Size]) { |v| v.dig('UsageData', 'RefCount').to_i.positive? },
            build_cache: objects_usage(report['BuildCache'], 'Size') { |b| b['InUse'] }
          )
        end

        def objects_usage(objects, size_key)
          objects = Array(objects)
          size = ->(o) { [o.dig(*Array(size_key)).to_i, 0].max }
          idle = objects.reject { |o| yield(o) }
          UsageCategory.new(total: objects.size, active: objects.size - idle.size,
                            bytes: objects.sum(&size), reclaimable: idle.sum(&size))
        end

        def nanoseconds_to_seconds(nanoseconds)
          nanoseconds && nanoseconds / 1e9
        end

        def working_set(memory)
          usage = memory['usage']
          return nil if usage.nil?

          cache = memory.dig('stats', 'inactive_file') || memory.dig('stats', 'total_inactive_file') || 0
          [usage - cache, 0].max
        end

        def known(number)
          number.nil? || number.negative? ? nil : number
        end

        def unix_time(seconds)
          seconds && Time.at(seconds).utc
        end

        def addresses(inspect)
          (inspect.dig('NetworkSettings', 'Networks') || {}).transform_values { |net| net['IPAddress'] }
        end

        # network events carry the container in the attributes
        def container_id(kind, payload, attributes)
          case kind
          when :container then payload['id'] || payload.dig('Actor', 'ID')
          when :network then attributes['container']
          end
        end
      end
    end
  end
end
