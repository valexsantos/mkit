# frozen_string_literal: true

module MKIt
  module Container
    # Runtime neutral values of what a runtime lists and reports (see Containers#list, Images#list, Volumes#list and
    # System). A size that the runtime does not know is nil.

    # a container, running or not
    ContainerSummary = Struct.new(:id, :name, :image, :state, :status, :created_at, keyword_init: true)

    # an image: tags are the "repo:tag" it is known by, containers how many use it
    Image = Struct.new(:id, :tags, :size, :shared_size, :containers, :created_at, keyword_init: true)

    # a named volume: size and ref_count come with the usage numbers (nil when the runtime does not say)
    VolumeInfo = Struct.new(:name, :driver, :mountpoint, :size, :ref_count, :created_at, keyword_init: true)

    # the runtime itself
    SystemInfo = Struct.new(:name, :version, :api_version, :os, :kernel, :driver, :root_dir, :cpus, :memory,
                            :containers_total, :containers_running, :images, keyword_init: true)

    # what a kind of object takes in the storage: how many, how many are in use, bytes and bytes that can be freed
    UsageCategory = Struct.new(:count, :active, :size, :reclaimable, keyword_init: true)

    DiskUsage = Struct.new(:images, :containers, :volumes, :build_cache, keyword_init: true)
  end
end
