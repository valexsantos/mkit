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
| `mkit_pods` | `phase` | pods by [phase](probes.md#phases) |
| `mkit_pod_restarts_total` | `service`, `pod` | restarts of a pod (a counter) |
| `mkit_pod_cpu_usage_seconds_total` | `service`, `pod` | the CPU the container of a pod has used, in seconds (a counter: `rate()` of it is the cores in use) |
| `mkit_pod_memory_usage_bytes` | `service`, `pod` | the memory the container holds, without the cache the kernel can take back |
| `mkit_pod_memory_limit_bytes` | `service`, `pod` | the memory limit of the service of the pod; a service without one has none, and the pod has no sample |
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

Two alerts that come to mind:

```yaml
- alert: MKItLoopStuck
  expr: mkit_loop_healthy == 0
  for: 2m
- alert: MKItPodRestarting
  expr: increase(mkit_pod_restarts_total[10m]) > 3
```
