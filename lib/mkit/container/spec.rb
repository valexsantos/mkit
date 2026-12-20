# frozen_string_literal: true

require 'shellwords'
require 'mkit/ctypes'
require 'mkit/pod_environment'
require 'mkit/quantity'
require 'mkit/vault/resolver'

module MKIt
  module Container
    # Runtime neutral description of the container a pod needs.
    class Spec
      # the label of every container mkit creates: the runtime has no other way to tell them from the ones of others
      MANAGED_LABEL = { 'mkit.managed' => 'true' }.freeze

      attr_reader :name

      def initialize(name:, service:)
        @name = name
        @service = service
      end

      def image
        @service.image
      end

      # the variables of every pod (mkit.pod.environment) and then the ones of the service, which win. The ones that
      # are a reference to a vault are read now (Vault::Error when it cannot): the value is only in this call.
      def env
        own = (@service.service_config || [])
              .select { |c| c.ctype == MKIt::CType::ENVIRONMENT.to_s }
              .to_h { |c| [c.key.to_s, c.value.to_s] }
        variables = MKIt::PodEnvironment.for(service: @service, pod_name: @name).merge(own)
        MKIt::Vault::Resolver.resolve(variables).map { |key, value| "#{key}=#{value}" }
      end

      def labels
        MANAGED_LABEL
      end

      def binds
        (@service.volume || []).map { |v| "#{v.name}:#{v.path}" }
      end

      def command
        Shellwords.split(@service.command.to_s)
      end

      def network
        @service.pods_network
      end

      def dns
        @service.my_dns
      end

      # The amounts are in the format of MKIt::Quantity (see Resource.validate)
      def cpu_millicores
        MKIt::Quantity.millicores(resource&.cpu_limits)
      end

      def memory_mib
        MKIt::Quantity.mebibytes(resource&.memory_limits)
      end

      def memory_swap_mib
        MKIt::Quantity.mebibytes(resource&.memory_swap_limits)
      end

      # What the service asks for becomes weights: the cpu is shared by them when the host is short of it (1000m is
      # 1024 shares, at least 2 as the runtimes want), the memory is what the kernel leaves it before it takes it back.
      def cpu_shares
        millicores = MKIt::Quantity.millicores(resource&.cpu_requests)
        millicores && [millicores * 1024 / 1000, 2].max
      end

      def memory_reservation_mib
        MKIt::Quantity.mebibytes(resource&.memory_requests)
      end

      private

      def resource
        @service.resource
      end

    end
  end
end
