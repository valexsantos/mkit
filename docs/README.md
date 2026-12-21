[← MKIt README](../README.md)

# MKIt documentation

The [README](../README.md) is the way in: what MKIt is, how to install it and how to run your first service. These pages
have the details, one subject each.

## Set it up

| | |
|---|---|
| [Server configuration](server-configuration.md) | the daemon options and `mkit_config.yml`: HAProxy, network, runtime, authorization, the watchdog, workflows, jobs and the variables of every pod |
| [Running in a container](container-image.md) | the `Dockerfile`: what the container needs (host network, `NET_ADMIN`, the rootful socket), its configuration and how to move from a native install; and a VM with [Lima](https://lima-vm.io) on a Mac, with MKIt installed in it |
| [Client](client.md) | `mkit init`, the profiles of the servers a client talks to, every `mkit` command and how to read `mkit ps` |

## Describe a service

| | |
|---|---|
| [Service definition](service.md) | the YAML of a service in one page: ingress (HAProxy frontends and backends), resources, volumes, environment, and how to change one |
| [Probes and the supervisor](probes.md) | startup, liveness and readiness checks, restarts, the phases of a pod |
| [Secrets in a vault](vault.md) | `vault://` references in the environment of a service, the vaults of `mkit_config.yml`, and when the value is read |

## Operate

| | |
|---|---|
| [Autoscaling](autoscaling.md) | the `autoscale` block of a service: scale the pods from their CPU, `mkit hpa`, and how the operator and the autoscaler share the number of pods |
| [Rollouts, updates and stopping](rollouts.md) | how pods are replaced without a cut, `mkit rollout`, drain and grace, and what overlaps with what |
| [JSON API and web dashboard](api.md) | the dashboard, and the `/api/v1` endpoints |
| [Metrics for Prometheus](metrics.md) | `GET /metrics`: what it says, how to scrape it and two alerts |

## Inside MKIt

| | |
|---|---|
| [Container runtimes](container-runtimes.md) | Docker and rootful Podman: the configuration, what Podman needs, and how it differs |
| [Architecture](architecture.md) | how it works: startup, jobs, workflows, the container runtime and how to add one, the state of a pod, HAProxy. For those who change the code |
| [System tests](../integration/system/README.md) | the tests that run against a real `mkitd` |
| [Samples](../samples) | services (`apps/`), OpenBao for the vault (`vault/`), a systemd unit, daemontools (the `svc-*` helpers, the services of `mkitd` and HAProxy, the complete configuration and an `install`), and the metrics stack (`metrics/`) |

Release notes are in the [GitHub Releases](https://github.com/valexsantos/mkit/releases).
