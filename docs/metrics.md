[← MKIt documentation](README.md)

# Metrics for Prometheus

`GET /metrics` answers in the [text format of Prometheus](https://prometheus.io/docs/instrumenting/exposition_formats/). It reads
only what is cheap (the services, the loops, the database, the host and the runtime's own counters), and MKIt keeps no history of
it: that is for Prometheus.

It is **open**: it asks for no key, the rest of the API still does. It says the names of the services and how many pods they have, so
it is for a network where only Prometheus and you reach the port. The `scrape_config`:

```yaml
scrape_configs:
  - job_name: mkit
    scheme: https
    tls_config: { ca_file: /etc/prometheus/mkit-ca.pem }   # a copy of mkit.crt: never mkit.pem, it has the private key
    static_configs:
      - targets: ['mkit.example.com:4567']
```

[samples/metrics](../samples/metrics) has the configuration of Prometheus, its alerts, an OpenTelemetry collector for the pods and a
Grafana dashboard.

What it says is left out, not said as zero, when it could not be read (a locked database, a host without `/proc`).

| metric | labels | |
|---|---|---|
| `mkit_info` | `version` | always 1 |
| `mkit_uptime_seconds` | | since the daemon started |
| `mkit_services` | `status` | services by status |
| `mkit_service_pods`, `mkit_service_pods_ready` | `service` | pods of a service, and the ones that are ready |
| `mkit_service_tag` | `service`, `tag` | 1 for each [tag](service.md#tags) of a service (a service without tags has none): it is not a label of the other series, so a tag does not multiply them; [join it](#tags-of-a-service) to the ones you want |
| `mkit_pods` | `phase` | pods by [phase](probes.md#phases) |
| `mkit_pod_restarts_total` | `service`, `pod` | restarts of a pod (a counter) |
| `mkit_service_restarts_total` | `service`, `reason` | restarts of the pods of a service by why the container ended: `liveness`, `startup` (a [probe](probes.md) failed), `oom` (the kernel killed it for its memory), `crash` (it ended with a code that is not 0), `exit` (it ended with 0), `requested` (mkit stopped it: `mkit stop`, `restart`) or `unknown` ([why](#why-a-pod-restarts)). Kept by service, so a rollout does not lose it |
| `mkit_pod_time_to_ready_seconds` | `service`, `pod` | seconds the pod took to be ready since its container started (no sample while it is not ready) |
| `mkit_pod_cpu_usage_seconds_total` | `service`, `pod` | the CPU the container of a pod has used, in seconds (a counter: `rate()` of it is the cores in use) |
| `mkit_pod_memory_usage_bytes` | `service`, `pod` | the memory the container holds, without the cache the kernel can take back |
| `mkit_pod_memory_limit_bytes` | `service`, `pod` | the memory limit of the service of the pod; a service without one has none, and the pod has no sample |
| `mkit_pod_memory_request_bytes` | `service`, `pod` | the memory the service of the pod requests |
| `mkit_pod_cpu_request_cores`, `mkit_pod_cpu_limit_cores` | `service`, `pod` | the CPU the service of the pod requests and the limit of it, in cores (`500m` is 0.5); a pod without one has no sample |
| `mkit_pod_cpu_saturation_ratio` | `service`, `pod` | the CPU in use over the CPU limit; near 1 the pod is held back by the limit. No sample without a limit or before two readings |
| `mkit_pod_cpu_periods_total`, `mkit_pod_cpu_throttled_periods_total`, `mkit_pod_cpu_throttled_seconds_total` | `service`, `pod` | the CPU throttling, for a pod with a CPU limit ([how](#cpu-throttling)) |
| `mkit_service_cpu_utilization_ratio` | `service` | the CPU its pods use over what they requested (1 is all of it); the pods that have no rate yet do not count, and a service that requested no CPU has none |
| `mkit_service_replicas` | `service`, `kind` (`min`, `max`, `desired`) | the least and the most pods of a service, and the ones it keeps (`desired`: [`mkit scale`](rollouts.md#mkit-scale), or the [autoscaler](autoscaling.md)) |
| `mkit_service_hpa_enabled` | `service` | 1 when the [autoscaler](autoscaling.md) of a service is on, 0 when it is off; only the services that have an `autoscale` block |
| `mkit_hpa_state` | `service`, `reason` | what the [autoscaler](autoscaling.md#what-it-is-doing) of a service is doing: 1 for the state it is in, 0 for the others (`scaling_up`, `scaling_down`, `waiting_window`, `steady`, `no_reading`, `busy`); only the services that have it on |
| `mkit_hpa_recommended_replicas` | `service` | the pods the CPU asks for, before the windows hold it (no sample without a reading) |
| `mkit_hpa_target_ratio` | `service` | the CPU it aims at, over what the pods requested (`0.7` for a target of 70); the services that have an `autoscale` block |
| `mkit_hpa_blocked_seconds` | `service` | seconds it still waits before it acts on what it wants (a window to fill, or the time since the last change); no sample when it is not waiting |
| `mkit_dns_queries_total` | `type` (`A`, `AAAA`, `PTR`, `other`), `result` | queries the DNS of MKit ([the names](service.md)) answered, and what it did: `answered`, `nodata` (the name is a service and the type has no record), `nxdomain` (no host has that address), `forwarded` (the resolver of the system answered) or `failed` (it did not: [why](#the-dns)). Not said until it is asked something |
| `mkit_dns_forward_duration_seconds` | `le` | a histogram of the seconds the DNS waited for the resolver of the system, for the names that are not a service |
| `mkit_collector_age_seconds` | | seconds since the pods were read for the numbers above |
| `mkit_loop_healthy` | `loop` | 1 when a loop of the daemon is ticking, 0 when it is stuck |
| `mkit_loop_last_tick_timestamp_seconds` | `loop` | when it last ticked |
| `mkit_jobs` | `status` | jobs by status |
| `mkit_oldest_processing_job_seconds` | | the job that has been processing for longest |
| `mkit_database_bytes` | | the size of the database file |
| `mkit_host_load` | `window` (`1m`, `5m`, `15m`) | load average |
| `mkit_host_cpus`, `mkit_host_memory_total_bytes`, `mkit_host_memory_available_bytes` | | the host |
| `mkit_runtime_up` | | 1 when the container runtime answers (the next ones are left out when it does not) |
| `mkit_runtime_containers` | `state` (`running`, `other`) | containers of the runtime |
| `mkit_runtime_images` | | images of the runtime |

## What the pods use

The CPU and memory of the pods are not asked of the runtime at each scrape: a collector of the daemon reads them every
`collector.interval` seconds (15) and keeps the last `collector.window` of them in memory (see
[the configuration](server-configuration.md#collector)), and `/metrics` says what it holds. What it holds is gone with the daemon,
the history is Prometheus's. A pod it could not read (gone, the runtime did not answer) has no sample, and what is older than
three intervals is not said, so `mkit_collector_age_seconds` is never far behind what the numbers are.

The CPU in use of a pod (`mkit_pod_cpu_saturation_ratio`, `mkit_service_cpu_utilization_ratio`) is its CPU over about the last
`collector.rate_window` seconds (60: the readings in it, which are a little more than an interval apart), so a peak shorter than
that is spread out.

### CPU throttling

A pod with a CPU limit is held back when it asks for more, and the three counters above say how often. Where they come from depends on
the runtime, and there is nothing to configure:

- **Docker** counts it and says it in its API.
- **Podman** says zero for it in its API (4.9.3), with a limit or without one, so it is not used: mkitd reads it from the `cpu.stat` of
  the cgroup of each container. That needs cgroup v2 and permission on `/sys/fs/cgroup` (mkitd runs as root, on the host of the
  runtime). When it cannot, the log says so once and the counters are left out.

A pod with no CPU limit has no quota, so no counters. `rate(mkit_pod_cpu_throttled_periods_total[5m]) /
rate(mkit_pod_cpu_periods_total[5m])` is the share of time a pod was held back. `mkit_pod_cpu_saturation_ratio` says the same without
them (the CPU in use over the limit: near 1 it is held back), on any runtime.

### Why a pod restarts

`mkit_pod_restarts_total` says how many times a pod restarted, and `mkit_service_restarts_total{reason}` says why the pods of a service did. The
reason is the one of the container that ended, and it counts when the pod starts again:

- `liveness` and `startup`: the probe failed and mkit stopped the container. This wins over what the exit code says (a container that
  does not stop in time is killed, and ends with 137).
- `oom`: the container was killed for passing its memory limit. Docker says it (`OOMKilled`). **Podman does not** (4.9: `OOMKilled` is
  false, no event, and the cgroup goes with the container), so for a container that ended with 137 mkitd reads the log of the kernel
  (`/dev/kmsg`: the `oom-kill:` line has the id of the container). That needs the permission to read it, which mkitd has as `root`; without
  it the restart is a `crash` with code 137.
- `crash` and `exit`: it ended by itself, with a code that is not 0 or with 0.
- `requested`: mkit stopped it (`mkit stop` and `start`, `mkit restart`).
- `unknown`: nobody saw it end (the daemon was down).

`increase(mkit_service_restarts_total{reason="oom"}[1h]) > 0` is the alert that says a service needs more memory.

### The DNS

Every pod resolves its names with the DNS of MKit, which answers the services and the addresses of its network itself and forwards the
rest to the resolver of the system, so a slow or silent resolver makes every pod slow with nothing else to show it.
`mkit_dns_queries_total` says what it did with each query (the types it does not know are `other`), and
`mkit_dns_forward_duration_seconds` how long it waited for the ones it forwarded:

```
histogram_quantile(0.95, sum by (le) (rate(mkit_dns_forward_duration_seconds_bucket[5m])))
```

The resolver does not tell the DNS that it failed: Async::DNS answers SERVFAIL (or REFUSED) in its place, and that is what counts as
`failed`; an NXDOMAIN of the resolver is an answer, so it is `forwarded`. The counts are in memory and begin again with the daemon.

### Tags of a service

`mkit_service_tag{service="web",tag="load-test"} 1` is there for each [tag](service.md#tags) of a service. A tag is not a label of the
other series (it would multiply them, and every `mkit tag` would start new ones), so to look at a group you join it by `service`. The CPU
the pods of the services with the tag `load-test` use:

```
sum by (service) (rate(mkit_pod_cpu_usage_seconds_total[1m]))
  * on (service) group_left () mkit_service_tag{tag="load-test"}
```

A service with several tags has a series for each, so ask for **one** tag in the selector (`tag="load-test"`), as above, or the join
counts the service once per tag. In Grafana a variable with `label_values(mkit_service_tag, tag)` gives the list to pick from.

Two alerts that come to mind:

```yaml
- alert: MKItLoopStuck
  expr: mkit_loop_healthy == 0
  for: 2m
- alert: MKItPodRestarting
  expr: increase(mkit_pod_restarts_total[10m]) > 3
```
