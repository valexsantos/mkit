# frozen_string_literal: true

require 'shellwords'
require 'mkit/ctypes'
require 'mkit/pod_environment'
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

      # Limits are expressed as '\d+m' (millicores / MiB), see Resource.validate
      def cpu_millicores
        amount(resource&.cpu_limits)
      end

      def memory_mib
        amount(resource&.memory_limits)
      end

      def memory_swap_mib
        amount(resource&.memory_swap_limits)
      end

      private

      def resource
        @service.resource
      end

      def amount(value)
        value.nil? ? nil : value.to_s.delete_suffix('m').to_i
      end
    end
  end
end
