# Metrics

Samples to watch MKIt with Prometheus and Grafana. See [docs/metrics.md](../../docs/metrics.md) for what `GET /metrics` says.

| file | |
|---|---|
| [prometheus.yml](prometheus.yml) | scrapes the daemon (`/metrics`, which asks for no key) and the collector |
| [alerts.yml](alerts.yml) | the rules Prometheus loads: daemon down, loop stuck, runtime down, pods not ready or restarting, pod memory near its limit, pod CPU high, job stuck |
| [otel-collector.yml](otel-collector.yml) | the pods push OTLP to it and Prometheus reads it: the targets of Prometheus do not change when pods come and go |
| [grafana-service.yml](grafana-service.yml) | Grafana as a service of MKIt (`mkit create`), with a volume for its data, probes on `/api/health` and the address of the Prometheus service to use as its data source |
| [grafana-dashboard.json](grafana-dashboard.json) | the daemon: services, pods, restarts, CPU and memory of each pod (with a filter by service), jobs, database, host and runtime (Dashboards > Import) |

Give the pods the
address of the collector with `mkit.pod.environment` (the comment of `otel-collector.yml` has it).
