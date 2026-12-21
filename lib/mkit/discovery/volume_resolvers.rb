# frozen_string_literal: true

require 'mkit/ctypes'
require 'mkit/discovery/registry'

module MKIt
  module Discovery
    # `volume://name:/path`: a named volume of the container runtime, created on deploy. `docker://` is the name it had
    # (it still answers to it).
    class DockerVolumeResolver
      def initialize(volumes: nil)
        @volumes = volumes
      end

      def scheme = 'volume'
      def ctype = MKIt::CType::DOCKER_STORAGE
      def deploy(ref) = volumes.create(ref.name)
      def remove(ref) = volumes.remove(ref.name)
      def uri(ref) = "volume://#{ref.name}:#{ref.path}#{ref.mode_suffix}"

      private

      def volumes
        @volumes || MKIt::Container::Registry.api.volumes
      end
    end

    # `/host/dir:/path`: a bind of a host directory, nothing to create.
    class LocalVolumeResolver
      def scheme = 'local'
      def ctype = MKIt::CType::LOCAL_STORAGE
      def deploy(_ref); end
      def remove(_ref); end
      def uri(ref) = "#{ref.name}:#{ref.path}#{ref.mode_suffix}"
    end

    def self.registry
      @registry ||= Registry.new.register(DockerVolumeResolver.new, aliases: ['docker']).register(LocalVolumeResolver.new)
    end
  end
end
