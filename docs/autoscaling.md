# Autoscaling

A service with an [`autoscale` block](service.md#autoscale) has its number of pods follow the CPU they use: more pods when
they use more than the target of what each one **requested** (`resources.requests.cpu`), fewer when they use less. The
daemon decides from what its own [collector](metrics.md#what-the-pods-use) reads (nothing else is needed: Prometheus is not
in the loop), between the `min_replicas` and the `max_replicas` of the service.

```yaml
resources:
  min_replicas: 2
  max_replicas: 10
  requests:
    cpu: 500m
autoscale:
  target: 70
  scale_up:   { window: 30 }
  scale_down: { window: 300 }
```

```
mkit hpa on web        # turn it back on (the service must have the block, and room: min_replicas below max_replicas)
mkit hpa status web
mkit hpa off web
```

Defining the block is asking for the autoscaler: a `create` or an `update` with it turns it on (unless `min_replicas` and
`max_replicas` are the same: there is nothing to scale), and one without it turns it off. `mkit hpa on|off` and
`mkit scale` change it afterwards, until the next update.

## What it does

Every `mkit.hpa.interval` seconds (15), for each service that has it on:

1. It takes the CPU the **ready** pods use over what they requested (an average, over the last
   `collector.rate_window` seconds). A pod that became ready less than `mkit.hpa.warmup` seconds ago (60) does not count,
   nor does one that is not ready. Without any reading (the daemon just started, the pods have no rate yet) nothing is decided.
2. It works out `ceil(pods x use / target)`, held to `min_replicas` and `max_replicas`. Inside `mkit.hpa.tolerance` (10 %)
   around the target nothing changes: with a target of 70 it acts above 77 and below 63.
3. It does not act on that number but on a **stabilized** one, so a peak or a dip does not make the pods jump:
   - **up**: the smallest recommendation of the last `scale_up.window` seconds (30), when it is above the pods it has. A
     window of 0 acts on the first recommendation;
   - **down**: the biggest recommendation of the last `scale_down.window` seconds (300), when it is below, and **one pod at
     a time**: no sooner than one window after the last change.
4. It asks for the new number as a job, which the supervisor then settles like any other
   [scale](rollouts.md#mkit-scale): pods created, or retired one at a time with the drain.

It decides nothing while a rollout, a scale, or the creation or retirement of a pod is going on, or the pods are not what
the service wants: it would count them twice.

After a restart of the daemon the history is gone: the windows start again, so nothing is done before a whole window of
what it saw (a quiet first minute is not a reason to shrink). The pods the service keeps (`desired`) stay, they are in the
database.

## What it is doing

`mkit hpa status` says what it sees and wants. For a graph, `/metrics` says what it is doing and why (see [metrics](metrics.md)):

| state (`mkit_hpa_state{reason}`) | |
|---|---|
| `scaling_up`, `scaling_down` | it asked for a new number of pods in this tick |
| `waiting_window` | the CPU asks for a number, and the windows do not agree yet (or the history is not a whole window, or the last change is too recent to go down): `mkit_hpa_blocked_seconds` says how long is left, when it knows |
| `steady` | the number it has is the one the CPU asks for (inside the tolerance, or held by `min_replicas` and `max_replicas`) |
| `no_reading` | the pods have no CPU reading yet (warm-up), so nothing is decided |
| `busy` | the pods are not what the service wants, or a job is changing them (a rollout, a scale, pods being created or retired) |

`mkit_hpa_recommended_replicas` is what the CPU asks for **before** the windows hold it, next to `mkit_service_replicas{kind="desired"}`
(what it keeps) and `mkit_hpa_target_ratio` against `mkit_service_cpu_utilization_ratio`: the distance between the two is why it is waiting. How many
times it scaled in the last hour is `changes(mkit_service_replicas{service="web", kind="desired"}[1h])`. All of this lives in the memory of the
daemon, as the windows do: it begins again when the daemon does.

## The operator, and the autoscaler

`mkit scale <service> <replicas>` is the operator taking over: it sets the pods the service keeps (inside its min and max)
and turns the autoscaler off, and says so. `mkit scale <service> --min 2 --max 8` changes the bounds only, with the
autoscaler as it was; the bounds changed that way last until the next `mkit update`, which says them again from the
definition. `mkit ps` marks a service that has an autoscaler that is off. `mkit_service_replicas{kind="desired"}` and
`mkit_service_hpa_enabled` are in [the metrics](metrics.md).

## Not done

- Only the CPU is a signal. Memory does not come down when pods are added (heaps and caches keep it), so a service that
  scales on it ends at its maximum and stays there; it is [collected](metrics.md) and a limit still kills a pod that
  passes it, but it does not decide the number of pods.
- A request is not a reservation: nothing stops `max_replicas x requests.cpu` from passing the cores of the host.
  `mkit hpa status` warns when it does.
- Scaling down is one pod per window.
