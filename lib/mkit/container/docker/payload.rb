# frozen_string_literal: true

module MKIt
  module Container
    module Docker
      # Builds the Docker Engine API "create container" payload from a Container::Spec.
      class Payload
        MIB = 1024 * 1024

        def initialize(spec)
          @spec = spec
        end

        def to_h
          payload = { 'Image' => @spec.image, 'Env' => @spec.env, 'Labels' => @spec.labels, 'HostConfig' => host_config }
          cmd = @spec.command
          payload['Cmd'] = cmd unless cmd.empty?
          payload
        end

        private

        def host_config
          {
            'Binds' => @spec.binds,
            'NetworkMode' => @spec.network,
            'Dns' => [@spec.dns].compact,
            # restarting is up to mkit (the supervisor), not the runtime
            'RestartPolicy' => { 'Name' => 'no' }
          }.merge(limits)
        end

        def limits
          {
            'NanoCpus' => @spec.cpu_millicores&.*(1_000_000),
            # the memory of a pod is the total, memory and swap together: the same value says there is no swap on top
            'Memory' => @spec.memory_mib&.*(MIB),
            'MemorySwap' => @spec.memory_mib&.*(MIB),
            'CpuShares' => @spec.cpu_shares,
            'MemoryReservation' => @spec.memory_reservation_mib&.*(MIB)
          }.compact
        end
      end
    end
  end
end
