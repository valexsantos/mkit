# frozen_string_literal: true

require 'mkit/container/errors'
require 'mkit/container/spec'
require 'mkit/container/networks'

module MKIt
  # What can be removed from the runtime to free space. The runtime only knows containers: the image or the volume of
  # a stopped service has none and looks unused to it. Here "unused" is what no container and no service of mkit
  # (see UsedBy) needs, so a prune never takes the data of a service that is only stopped.
  class Prune
    Item = Struct.new(:name, :bytes)
    Failure = Struct.new(:name, :message)
    # items: what was removed (what would be, on a dry run); bytes: their size, the most that is freed (the layers
    # that images share stay while another image has them)
    Result = Struct.new(:dry_run, :items, :failed) do
      def bytes
        items.sum { |item| item.bytes.to_i }
      end
    end

    def initialize(runtime, used_by)
      @runtime = runtime
      @used_by = used_by
    end

    # the ones mkit created (see Container::Spec::MANAGED_LABEL) that are not running and that no pod owns: what is left
    # of a pod that is gone (the database was lost, the service removed while mkitd was down). A pod that is only
    # stopped is kept, and so is any container of somebody else.
    def containers(dry_run:)
      candidates = @runtime.containers.list.select { |container| orphan_container?(container) }
      sweep(candidates, dry_run, :name.to_proc) { |container| @runtime.containers.remove(container.name) }
    end

    # the empty networks that the runtime did not make and no service of mkit runs in (a service makes its network again
    # when it starts, but one it uses is not offered). A network that has a container is the runtime's to refuse.
    def networks(dry_run:)
      candidates = @runtime.networks.list.select { |network| unused_network?(network) }
      sweep(candidates, dry_run, :name.to_proc) { |network| @runtime.networks.remove(network.name) }
    end

    def images(dry_run:)
      candidates = @runtime.images.list.select { |image| unused_image?(image) }
      sweep(candidates, dry_run, ->(image) { image_name(image) }) { |image| remove_image(image) }
    end

    def volumes(dry_run:)
      candidates = @runtime.volumes.list.select { |volume| unused_volume?(volume) }
      sweep(candidates, dry_run, :name.to_proc) { |volume| @runtime.volumes.remove(volume.name) }
    end

    # every tag of the image goes (the last one takes the image); an image without tags goes by its id
    def remove_image(image)
      refs(image).each { |ref| @runtime.images.remove(ref) }
    end

    private

    STOPPED = %w[exited dead created].freeze

    def orphan_container?(container)
      managed?(container) && STOPPED.include?(container.state) && @used_by.container(container.name).nil?
    end

    def managed?(container)
      labels = container.labels.to_h
      MKIt::Container::Spec::MANAGED_LABEL.all? { |key, value| labels[key] == value }
    end

    # the listing does not say the containers of a network: each one is looked at
    def unused_network?(network)
      return false if MKIt::Container::Networks::PREDEFINED.include?(network.name) || !@used_by.network(network.name).empty?

      @runtime.networks.detail(network.name)&.containers&.empty? || false
    end

    # containers is nil when the runtime did not say: then it is not known to be unused
    def unused_image?(image)
      image.containers&.zero? && @used_by.image(image.tags).empty?
    end

    def unused_volume?(volume)
      volume.ref_count&.zero? && @used_by.volume(volume.name).empty?
    end

    def sweep(candidates, dry_run, namer)
      result = Result.new(dry_run, [], [])
      candidates.each { |candidate| attempt(result, namer.call(candidate), candidate, dry_run) { yield candidate } }
      result
    end

    # a refusal of the runtime is reported, the others still go
    def attempt(result, name, candidate, dry_run)
      yield unless dry_run
      result.items << Item.new(name, candidate.respond_to?(:bytes) ? candidate.bytes : nil) # a network takes no space of its own
    rescue MKIt::Container::Error => e
      result.failed << Failure.new(name, e.message)
    end

    def refs(image)
      image.tags.empty? ? [image.id] : image.tags
    end

    def image_name(image)
      image.tags.empty? ? image.id : image.tags.join(', ')
    end
  end
end
