# frozen_string_literal: true

require 'mkit/container/docker/containers'
require 'mkit/container/podman/mapper'
require 'mkit/container/cpu_stat'

module MKIt
  module Container
    module Podman
      # Container operations through the Docker compatible API of Podman.
      class Containers < Docker::Containers
        LIBPOD = '/v4.0.0/libpod/containers'
        CGROUP_ROOT = '/sys/fs/cgroup'

        def initialize(client, mapper: Mapper, cgroup_root: CGROUP_ROOT)
          super(client, mapper: mapper)
          @cgroup_root = cgroup_root
          @warned = false
          @warn_lock = Mutex.new
        end

        # The API of Podman says zero for the CPU throttling: it is read from the cgroup of the container (v2), which is
        # on the host of the runtime, where the daemon runs. What cannot be read is left out, with a line in the log.
        def stats(id)
          stats = super
          return stats if stats.nil?

          throttling = read_throttling(id)
          return Stats.new(**stats.to_h, **throttling) if throttling

          warn_once
          stats
        end

        # the compatible inspect does not have it, libpod says it (`State.CgroupPath`, `/machine.slice/libpod-<id>.scope`)
        def cgroup_path(id)
          @client.get("#{LIBPOD}/#{id}/json")&.dig('State', 'CgroupPath')
        end

        private

        def read_throttling(id)
          path = cgroup_path(id)
          path && Container::CpuStat.read(File.join(@cgroup_root, path, 'cpu.stat'))
        end

        # one line of the log for what would be said at every reading of every pod (the readings run together)
        def warn_once
          first = @warn_lock.synchronize { @warned ? false : (@warned = true) }
          return unless first

          MKItLogger.warn('the CPU throttling of a Podman container could not be read from its cgroup (the daemon needs ' \
                          'cgroup v2 and permission on /sys/fs/cgroup): it is left out')
        end
      end
    end
  end
end
