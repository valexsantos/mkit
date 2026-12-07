# Metrics

Samples to watch MKIt with Prometheus and Grafana. See [docs/metrics.md](../../docs/metrics.md) for what `GET /metrics` says.

| file | |
|---|---|
| [prometheus.yml](prometheus.yml) | scrapes the daemon (`/metrics`, with a client id) and the collector |
| [alerts.yml](alerts.yml) | the rules Prometheus loads: daemon down, loop stuck, runtime down, pods not ready or restarting, job stuck |
| [otel-collector.yml](otel-collector.yml) | the pods push OTLP to it and Prometheus reads it: the targets of Prometheus do not change when pods come and go |
| [grafana-dashboard.json](grafana-dashboard.json) | the daemon: services, pods, restarts, jobs, database, host and runtime (Dashboards > Import) |

Add a client id for Prometheus to `clients` in `mkit_config.yml`, put it in the file `credentials_file` points to (see the warning in [metrics.md](../../docs/metrics.md)), and give the pods the
address of the collector with `mkit.pod.environment` (the comment of `otel-collector.yml` has it).
