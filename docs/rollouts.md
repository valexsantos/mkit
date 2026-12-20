[← README](../README.md) · [Documentation](README.md)

# Rollouts, updates and stopping

How a service changes while it runs: how its pods are replaced without cutting requests, what `mkit update`,
`mkit rollout`, `mkit stop` and `mkit start` do to a rollout in progress, and how a pod leaves.

## A rolling update

`mkit update <service.yaml>` gives the service a new **version** and applies the new definition. The pods that are
still on an older version are replaced **one at a time**:

1. a new pod is created, with the new definition;
2. the rollout waits until the new pod is **ready** (its readiness probe passes, see [probes](probes.md); without probes,
   as soon as it has an address). It waits at most `mkit.workflow.ready_timeout` (300 s);
3. the old pod leaves the proxy but **keeps running**, so what it was serving finishes (the *drain*);
4. after `drain_seconds` the old pod is stopped, with `termination_grace_seconds` to exit, and removed;
5. the next old pod is replaced.

There is always a pod serving: the service never has fewer ready pods than it needs, and has one more than wanted while
a replacement is in progress. Requests in progress are not cut: with 8 requests of 1 s always in flight, a rollout
loses none.

If the new pod does not come up (the container fails, or it is not ready in time) the replacement is undone: the new pod
is discarded and the old one stays in (or goes back into) the proxy. The service keeps serving what it had.

## `mkit rollout`

`mkit rollout <service>` replaces **every pod by a new one**, in the same way, without changing the definition. The
service gets a new version, so all its pods are older than it.

It is what to use when something is only read **when a container is created**: the environment of a container is
fixed at that moment, and a restart does not change it. After changing
[`mkit.pod.environment`](server-configuration.md#variables-of-every-pod) or the environment of a service, a rollout
gives the new values to the pods that are already running. Nothing rolls out by itself when a file changes: one edited
line would restart every service.

The [dashboard](api.md#web-dashboard) has the same operation, **Roll out**, with a confirmation.

## `mkit scale`

`mkit scale <service> [replicas] [--min <n>] [--max <n>]` changes the number of pods and the bounds they move in, with no
new version (no rollout):

```
mkit scale web 4                 # 4 pods; refused (400) when 4 is not between the min and the max of the service
mkit scale web --min 2 --max 6   # only the bounds: the number of pods and the autoscaler stay as they are
mkit scale web 6 --max 6         # the number with the bounds it needs (the check uses the new ones)
```

A number is the operator taking over: the service keeps that many pods (`desired_replicas`) and its autoscaler, if it has
one, is turned off. The min and the max (`1 <= min <= max`) are what the autoscaler may reach; a service that is not
autoscaled has the number of pods asked for, or its `min_replicas` when none was. A change to the bounds by command
lasts until the next `mkit update`, which says them again from the definition. The supervisor settles the replicas: the missing pods are created, and the ones in excess are **retired one at a time**:
the pod that does not serve goes first, otherwise the newest; it leaves the proxy, keeps serving what it has for
`drain_seconds`, and is stopped with the `termination_grace_seconds` of the service. A stopped service only gets the
number, and creates (or retires) the pods when it starts. A number below 1 is refused: `mkit stop` stops a service.

## `mkit rm-pod`

`mkit rm-pod <service> <pod>` removes **one pod without a cut**: it is a replacement, as in a rollout. A new pod starts,
the old one leaves when the new one is ready (with the drain below), so the service never has fewer pods than it
should. `mkit rm-pod --kill` (or `-k`; the box of the dashboard's **Remove**) stops the pod with no drain and no time to exit, and the
supervisor completes the replicas with a new pod. A service that is stopped kills the pod: nothing is being served.

## How a pod leaves

A pod that is replaced, retired or removed is not killed while the proxy still sends it traffic. Two times, in seconds, set
how it leaves:

| setting | default | what it is |
|---|---|---|
| `drain_seconds` | 5 | the pod leaves the proxy but its container runs on for this long, to finish what it has. `0` skips the drain: the pod is stopped at once |
| `termination_grace_seconds` | 5 | the time the container has to exit after the stop signal; then it is killed. `0` kills it at once |

`mkit.pod` in [`mkit_config.yml`](server-configuration.md#pod) has the values for every service. A service may set
`drain_seconds` and `termination_grace_seconds` at the root of its [definition](service.md#fields), and what it sets
wins. Docker's own default is 10 s, so a service that needs more time to stop (a database) should set its own.

`mkit stop`, `mkit restart` and `mkit rm` stop the pods with the grace of the service but **do not drain** them: the
whole service goes away, so there is nothing to keep serving.

## One operation at a time

The operations on a service (`start`, `stop`, `restart`, `rollout`, `scale`, `update`, `rm`) are jobs. The jobs of **one
service run one at a time, in order**; the jobs of different services run together (up to `mkit.jobs.threads`).
So:

* a rollout replaces **one pod at a time**. An `update` or a `rollout` made in the middle of a rollout does not start a
  second replacement: it records the new version, and the next replacement is already for it. The rollout ends on the
  last version;
* `mkit stop` in the middle of a rollout **stops the rollout**: the replacements in progress are undone (the new pod is
  discarded, the old one goes back into the proxy) and the service stays stopped, with nothing running;
* a **stopped** service is not rolled out: `mkit update` only records the new version. The pods that stayed on an
  older version are replaced when it starts (`mkit start`);
* `mkit rm` also cancels the rollouts in progress before removing the service.

## Repairing a service

`mkit start` (and `mkit restart`, which is stop and start) also repairs a service: it creates again the pods missing to
reach `min_replicas` and the network, and starts the pods that exist. A pod whose container was removed from outside
(for example with `docker rm`) is created again. See [probes](probes.md#the-supervisor) for what is restarted on its own.

## See also

[Probes and the supervisor](probes.md) · [Service definition](service.md) · [Server configuration](server-configuration.md) ·
[Command line](client.md#command-line)
