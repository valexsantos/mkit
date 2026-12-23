# frozen_string_literal: true

require 'time'
require 'mkit/container/networks'

module MKIt
  # What /api/v1 says about each resource, as plain hashes with string keys (the controller only turns them into
  # JSON). Times are ISO 8601 in UTC, durations are in seconds.
  module ApiPresenters
    module_function

    # what is not known (the runtime is away, or the pods were not yet brought in line with it) is not told as it was
    UNKNOWN = 'UNKNOWN'

    # known: false when what mkit has of the pods may be stale: their state is then UNKNOWN, and none is ready
    # hpa: the Hash of Service#hpa_status of a service that has an autoscale block (the others have none)
    def service(srv, now:, known: true, hpa: nil)
      pods = srv.pod.to_a
      {
        'id' => srv.id, 'name' => srv.name, 'ip' => srv.lease&.ip, 'ports' => ports(srv),
        'status' => known ? srv.status : UNKNOWN,
        'replicas' => srv.replicas, 'max_replicas' => srv.max_replicas, 'pods_ready' => known ? pods.count(&:ready?) : 0, 'pods_total' => pods.size,
        'pods_in_loop' => pods.count(&:restart_loop?), 'hpa' => hpa, 'pods' => pods.map { |p| pod(p, now: now, known: known) },
        'resources' => resources(srv), 'volumes' => srv.volume.map { |v| service_volume(v) }, 'tags' => srv.tags,
        'restart_reasons' => srv.restart_reasons
      }
    end

    # what the service asked for: the bounds of its replicas, and the requests and the limits it defined (only those)
    def resources(srv)
      srv.resource&.to_h || { 'min_replicas' => srv.min_replicas, 'max_replicas' => srv.max_replicas }
    end

    def service_volume(volume)
      { 'uri' => volume.uri, 'name' => volume.name, 'path' => volume.path, 'read_only' => volume.read_only ? true : false }
    end

    def pod(pod, now:, known: true)
      {
        'name' => pod.name, 'phase' => known ? pod.phase : UNKNOWN, 'ready' => known && pod.ready? ? true : false,
        'ip' => pod.ip,
        'restarts' => pod.restart_count, 'crash_count' => pod.crash_count, 'restart_loop' => pod.restart_loop?,
        'creation_error' => pod.creation_error, 'last_exit_code' => pod.last_exit_code,
        'time_to_ready_seconds' => pod.time_to_ready&.round(3)
      }.merge(pod_times(pod, now))
    end

    def pod_times(pod, now)
      {
        'created_at' => iso(pod.created_at), 'started_at' => iso(pod.started_at),
        'age_seconds' => seconds_since(pod.created_at, now),
        'up_seconds' => pod.live? ? seconds_since(pod.started_at, now) : nil,
        'next_restart_at' => iso(upcoming(pod.next_restart_at, now))
      }
    end

    def container(summary, owner)
      {
        'id' => summary.id, 'name' => summary.name, 'image' => summary.image, 'state' => summary.state,
        'status' => summary.status, 'created_at' => iso(summary.created_at), 'used_by' => owner
      }
    end

    # with_containers: the ones attached (the runtime says them when it is asked for the network alone)
    # container_owners: by the name of a container, the service whose pod it is (a container that is not a pod has none)
    def network(network, owners, with_containers: false, container_owners: {})
      list = {
        'id' => network.id, 'name' => network.name, 'driver' => network.driver, 'scope' => network.scope,
        'internal' => network.internal, 'subnets' => network.subnets, 'created_at' => iso(network.created_at),
        'predefined' => MKIt::Container::Networks::PREDEFINED.include?(network.name), 'used_by' => owners
      }
      return list unless with_containers

      list.merge('containers' => network.containers.map { |c| c.merge('used_by' => container_owners[c['name']]) })
    end

    def image(image, owners)
      {
        'id' => image.id, 'tags' => image.tags, 'bytes' => image.bytes, 'shared_bytes' => image.shared_size,
        'containers' => image.containers, 'created_at' => iso(image.created_at), 'used_by' => owners
      }
    end

    def volume(volume, owners)
      {
        'name' => volume.name, 'driver' => volume.driver, 'mountpoint' => volume.mountpoint, 'bytes' => volume.bytes,
        'ref_count' => volume.ref_count, 'created_at' => iso(volume.created_at), 'used_by' => owners
      }
    end

    # what a prune removed, or would remove on a dry run
    def prune(result)
      {
        'dry_run' => result.dry_run, 'bytes' => result.bytes,
        'items' => result.items.map { |item| { 'name' => item.name, 'bytes' => item.bytes } },
        'failed' => result.failed.map { |failure| { 'name' => failure.name, 'message' => failure.message } }
      }
    end

    # what the runtime stores, by kind of object
    def usage(usage)
      %w[images containers volumes build_cache].to_h do |kind|
        category = usage.public_send(kind)
        [kind, { 'total' => category.total, 'active' => category.active, 'bytes' => category.bytes,
                 'reclaimable' => category.reclaimable }]
      end
    end

    def system(info)
      {
        'name' => info.name, 'version' => info.version, 'api_version' => info.api_version, 'os' => info.os,
        'kernel' => info.kernel, 'driver' => info.driver, 'root_dir' => info.root_dir, 'cpus' => info.cpus,
        'memory' => info.memory, 'containers_total' => info.containers_total,
        'containers_running' => info.containers_running, 'images' => info.images
      }
    end

    def ports(srv)
      Array(srv.ingress&.frontends).map { |f| { 'mode' => f.mode, 'port' => f.port, 'ssl' => f.ssl? ? true : false } }
    end

    def iso(time)
      time&.utc&.iso8601
    end

    def seconds_since(time, now)
      time && (now - time).to_i
    end

    # a restart that is already past is not announced
    def upcoming(time, now)
      time if time && time > now
    end
  end
end
