[← README](../README.md) · [Documentation](README.md)

# Probes and the supervisor

How MKIt knows whether a pod works, keeps traffic away from a pod that cannot take it, and brings back a container that
died.

## Without probes

A pod is **live** while its container runs and **ready** as soon as it has an address. That is enough for many
services; probes make it stricter.

## Probes

A service may define up to three probes, in the `probes` section of its [definition](service.md):

| probe | question | when it fails |
|---|---|---|
| `startup` | has the application finished starting? | the container is restarted. The application has `failure_threshold * interval` seconds to start |
| `liveness` | is the container working? | the container is stopped and the supervisor starts it again |
| `readiness` | can it take traffic? | the pod leaves the proxy while it fails, and goes back when it passes. Nothing is restarted |

`startup` is for applications that take long (and a variable time) to start. Until it passes it is the only probe that
runs: the pod is live but not ready (phase `STARTING`) and `liveness` and `readiness` wait. Once it has passed, it does
not run again in that run of the container. The `initial_delay` of the other probes counts from the start of the
container, not from the startup passing. A [rollout](rollouts.md) waits `mkit.workflow.ready_timeout` (300 s) for a new
pod to be ready, so keep that above the time a `startup` probe allows.

A pod is not ready after a start until its readiness probe passes, so a new or restarted container receives no traffic
before it answers.

### Types

| `type` | what it does | passes when |
|---|---|---|
| `http` | `GET` on the pod `port` and `path` | the answer is 2xx or 3xx |
| `tcp` | connects to the pod `port` | the connection is accepted (databases, caches, anything that does not speak http) |
| `cmd` | runs `command` inside the container | it exits with 0 |

### Settings

```yaml
probes:
  startup:                  # optional
    type: http
    port: 8080
    path: /started
    interval: 2
    failure_threshold: 30   # 30 * 2 s to start
  liveness:                 # failing it restarts the container (with a backoff)
    type: http
    port: 8080
    path: /
    interval: 10
    timeout: 2
    failure_threshold: 3
  readiness:                # while failing, the pod is out of the proxy
    type: tcp
    port: 5672
    initial_delay: 5
```

| field | default | |
|---|---|---|
| `type` | | `http`, `tcp` or `cmd` (required) |
| `port` | | `1` to `65535`. Required for `http` and `tcp` |
| `path` | | starts with `/`. For `http` |
| `command` | | required for `cmd` |
| `interval` | 10 | seconds between runs |
| `timeout` | 2 | seconds a run may take |
| `failure_threshold` | 3 | failures in a row to be unhealthy |
| `success_threshold` | 1 | successes in a row to be healthy again |
| `initial_delay` | 0 | seconds after the container starts before the first run |

The defaults are the ones of [`mkit.watchdog.probes`](server-configuration.md#watchdog); a probe only needs the fields it
changes. They are copied into the probe when the service is created or updated. An invalid probe is refused when the
service is created.

## The supervisor

Docker does not restart anything: MKIt does. A pod is **wanted running** after `mkit start` or once its container was
created, and **wanted stopped** after `mkit stop`. The supervisor starts again every pod that is wanted running and whose
container is down: a crash, a kill, an out-of-memory, or a failed liveness probe. It starts the **same pod** (same
name and address), not a new one.

* The first restart is immediate. Then it waits `backoff_base` seconds, doubling each time (`5`, `10`, `20`...) up to
  `backoff_max`.
* A pod that stays live for `stable_after` seconds starts its backoff over.
* The count and the time of the next restart are stored, so the backoff survives a restart of `mkitd`.
* What `mkit stop` stopped stays stopped. A container stopped **from outside** (`docker stop`) is started again, and one
  that was removed from outside is created again.
* Nothing is restarted while `mkitd` is down. After a reboot of the host the containers start when `mkitd` does.

### Restart loops and replicas

A pod that crashed 3 times in a row, without staying live for `stable_after` seconds in between, is in a **restart
loop**: the API says `restart_loop: true` (and `crash_count`), and the dashboard shows it in the note of the pod, and the status of the
service in the list has a tooltip with how many pods are in a loop.

The kill of a pod (`DELETE /api/v1/services/:id/pods/:pod_id?graceful=false`, `mkit rm-pod --kill`, the box of the dashboard's **Remove**) is for the pod that misbehaves: the
container is stopped with no time to exit (no drain, no `termination_grace_seconds`) and removed, and the pod does not
come back; like every job of a service it waits for the one that is running, if any. The supervisor also completes the replicas of every service wanted running, so a new pod (new name, new
address) takes its place. A pod lost for any other reason is replaced the same way. Without `graceful=false` the pod is
replaced without a cut instead, see [`mkit rm-pod`](rollouts.md#mkit-rm-pod).

The values are in [`mkit.watchdog`](server-configuration.md#watchdog).

## Phases

`mkit ps` shows the phase of each pod, and the dashboard and the [API](api.md) too:

| phase | |
|---|---|
| `CREATING` | the container is not created yet |
| `STARTING` | the container runs and its `startup` probe has not passed |
| `RUNNING` | the container runs. With `ready` it takes traffic; with `not-ready` it does not |
| `RESTARTING` | it died and the supervisor will start it again; `mkit ps` shows when: `(restart in 12s)` |
| `STOPPED` | it is stopped (by `mkit stop`) |
| `FAILED` | the container could not be created (a missing image, for example). `mkit ps` shows the cause |

A pod that ends in `FAILED` never ran. Fix the cause (the image, say) and `mkit start` creates it again; the error is
cleared when it runs.

### The status of a service

The status of a service is worked out from the phases of its pods each time it is read, so it shows a pod that could not
be created or keeps crashing:

| status | |
|---|---|
| `RUNNING` | every pod runs (the ones that are only starting do not change it) |
| `DEGRATED` | some pods run and one failed, is coming back or is stopped (the spelling is the one the API has always had) |
| `RESTARTING` | no pod runs and they are all coming back |
| `FAILED` | no pod runs and one could not be created |
| `CREATING` | it has no pods yet, or none has started |
| `STOPPED` | it was stopped with `mkit stop` |

## Is the daemon alive?

The loops of `mkitd` (probes, supervisor, workflows, job manager) keep running even if one tick fails: the error is
logged and the next tick runs. `mkit health` lists them with their last tick and last error. It answers an error when a
loop is stuck or dead (no tick for three intervals plus a minute).

## When the container runtime is away

The probes and the supervisor stop while the daemon is not ready (the runtime does not answer, or the pods were not yet
read again): the daemon is alive, and it takes up where it was when it is ready. A probe that fails while the runtime
does not answer is not counted against the pod, so a runtime that goes away does not restart pods that are fine. The
services and pods are `UNKNOWN` meanwhile. See [`mkit ready`](client.md) and the
[architecture](architecture.md).

## See also

[Rollouts](rollouts.md) · [Service definition](service.md) · [Server configuration](server-configuration.md)
