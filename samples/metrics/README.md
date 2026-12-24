# Metrics

Samples to watch MKIt with Prometheus and Grafana. See [docs/metrics.md](../../docs/metrics.md) for what `GET /metrics` says.

Prometheus and Grafana as services of MKIt, with the defaults (the address of the network is `10.210.198.1`, and `mkitd -b 0.0.0.0` so
that the pods reach the daemon). They are written for those, with nothing to edit:

```
sudo cp -r samples/metrics /etc/mkit/metrics        # both services read this directory
mkit create samples/metrics/prometheus-service.yml
mkit create samples/metrics/grafana-service.yml     # Grafana is at the address of its service, user admin/admin (it asks for a new password)
```

Prometheus scrapes the daemon and keeps the alerts; Grafana already has Prometheus as its data source and the MKIt dashboard.

| file | |
|---|---|
| [prometheus-service.yml](prometheus-service.yml) | Prometheus as a service of MKIt: it reads `prometheus.yml` and `alerts.yml` from the directory above and keeps its data in a volume, up to 1GB (`--storage.tsdb.retention.size`: then it drops the oldest data, so the disk does not fill up; change it in `command`) |
| [prometheus.yml](prometheus.yml) | scrapes the daemon (`/metrics`, which asks for no key) at the address of MKIt's network. The collector job is commented: uncomment it when there is one |
| [alerts.yml](alerts.yml) | the rules Prometheus loads: daemon down, loop stuck, runtime down, pods not ready or restarting, a pod killed for its memory, pod memory near its limit, pod CPU high, job stuck |
| [grafana-service.yml](grafana-service.yml) | Grafana as a service of MKIt, with the provisioning below, probes on `/api/health` and a volume for its data |
| [grafana-provisioning](grafana-provisioning) | the data source (the Prometheus service) and the place the dashboard is read from |
| [grafana-dashboard.json](grafana-dashboard.json) | the daemon: services, pods, restarts, jobs, database, host and runtime; and, with a filter by service, the CPU and the memory of each service and of each pod side by side against what the service requested and its limit, how much a pod is held back, and the least and most pods of a service; why the pods restart (liveness, oom, crash...) and how long they take to be ready; what the autoscaler is doing and why (its state, the CPU against its target, what it recommends and the seconds it waits); the DNS (the queries by result and the wait for the resolver of the system). A **Tag** filter narrows the services (a service with no tags is always listed) |
| [otel-collector.yml](otel-collector.yml) | for pods that send OpenTelemetry: they push OTLP to a collector and Prometheus reads it. Not needed for the rest |

To use other addresses (another `my_network.ip`, a daemon that listens elsewhere, a certificate to verify), the comments of `prometheus.yml` say what to change.
