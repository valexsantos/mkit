# frozen_string_literal: true

module MKIt
  module Container
    # Runtime neutral values of what a runtime lists and reports (see Containers#list, Images#list, Volumes#list and
    # System). Sizes are in bytes (`bytes`); one that the runtime does not know is nil.

    # a container, running or not
    # (labels: what the runtime has on it, {} when none; bytes: what its writable layer takes, nil: the listing did not
    # work it out, which costs the runtime)
    ContainerSummary = Struct.new(:id, :name, :image, :state, :status, :created_at, :labels, :bytes, keyword_init: true)

    # what a container uses now (one reading): the CPU it has used since it started, in seconds (a counter), and the
    # memory it holds in bytes, without the cache the kernel can take back. nil: the runtime did not say.
    # The throttling is what the cgroup says (see CpuStat): the periods of the CPU quota, the ones the container was held
    # back in, and the seconds it was held; nil unless the daemon was told to read the cgroup (the runtime API's own
    # numbers are zero on Podman).
    Stats = Struct.new(:cpu_seconds, :memory_bytes, :periods, :throttled_periods, :throttled_seconds, keyword_init: true)

    # an image: tags are the "repo:tag" it is known by, containers how many use it
    Image = Struct.new(:id, :tags, :bytes, :shared_size, :containers, :created_at, keyword_init: true)

    # a named volume: bytes and ref_count come with the usage numbers (nil when the runtime does not say)
    VolumeInfo = Struct.new(:name, :driver, :mountpoint, :bytes, :ref_count, :created_at, keyword_init: true)

    # a network: subnets are [{ 'subnet', 'gateway' }]; containers are [{ 'name', 'ip' }] and nil in a listing (the runtime
    # only says which are attached when it is asked for that network)
    NetworkInfo = Struct.new(:id, :name, :driver, :scope, :internal, :subnets, :created_at, :containers, keyword_init: true)

    # the runtime itself
    SystemInfo = Struct.new(:name, :version, :api_version, :os, :kernel, :driver, :root_dir, :cpus, :memory,
                            :containers_total, :containers_running, :images, keyword_init: true)

    # what a kind of object takes in the storage: how many (total), how many are in use (active), their bytes and the
    # bytes that can be freed (reclaimable)
    UsageCategory = Struct.new(:total, :active, :bytes, :reclaimable, keyword_init: true)

    DiskUsage = Struct.new(:images, :containers, :volumes, :build_cache, keyword_init: true)
  end
end
