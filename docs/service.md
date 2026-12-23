[← README](../README.md) · [Documentation](README.md)

# Service definition

A service is described in a YAML file. `mkit create <service.yaml>` creates it and `mkit update <service.yaml>` changes
it. More examples are in [samples/apps](../samples/apps).

On this page: [fields](#fields) · [ingress](#ingress) · [resources](#resources) · [probes](#probes) ·
[volumes and environment](#volumes-and-environment) · [how a pod leaves](#how-a-pod-leaves) · [changing a service](#changing-a-service)

```yaml
service:
  name: httpbin                  # unique. Also its DNS name
  image: mccutchen/go-httpbin    # container image (pulled when it is not there)
  ingress:                       # how traffic gets in, through HAProxy (required)
    frontend:
      - name: http-in
        bind: { port: 80, mode: http }
        default_backend: server
    backend:
      - name: server
        bind: { port: 8080, mode: http }   # the port of the container
  resources:                     # optional
    min_replicas: 2
    limits: { cpu: 250m, memory: 256Mi }
  probes:                        # optional
    readiness: { type: http, port: 8080, path: / }
```

## Fields

| field | |
|---|---|
| `name` | unique name of the service; also its DNS name. The DNS of MKIt only has IPv4: it answers an `AAAA` (and any other type it has no record of) with no answer, and the client goes on with the `A` |
| `image` | the container image |
| `command` | optional command (shell-style quoting is understood) |
| `network` | the container network, created if it does not exist; `mkit` when empty |
| [`ingress`](#ingress) | the HAProxy frontends and backends. Required |
| [`resources`](#resources) | number of replicas and cpu and memory limits |
| [`probes`](#probes) | `startup`, `liveness` and `readiness` checks |
| `volumes` | `volume://<name>:<path>` is a managed volume (`docker://`, the name it had, is still accepted and shown as `volume://`), `/host/path:<path>` a host path; either one takes `:ro` after the path to be read only (`/etc/app:/etc/app:ro`) |
| `environment` | the environment variables of the containers |
| [`tags`](#tags) | labels to find a group of services |
| `drain_seconds` | seconds a pod keeps serving after it left the proxy, before it is stopped. Default `mkit.pod.drain_seconds` (5) |
| `termination_grace_seconds` | seconds a container has to exit after the stop signal, before it is killed. Default `mkit.pod.termination_grace_seconds` (5) |

## Ingress

The `ingress` section configures HAProxy. It is mandatory and needs at least one
`frontend` and one `backend`. A frontend is the public entry point; it forwards to a backend, which points to the
port of the service containers. See the [HAProxy configuration manual](https://docs.haproxy.org/3.1/configuration.html)
for the available `options`.

```yaml
ingress:
  frontend:
    - name: http-in-ssl          # unique
      options:                   # frontend section options (passed to HAProxy as is)
        - option httpclose
        - option forwardfor
      bind:
        port: 443                # a range (e.g. 8000-8080) is allowed: then the backend `port` must be blank
        mode: http               # tcp|http - mandatory
        ssl: true                # default false
        cert: /etc/ssl/certs/server.crt   # default: the MKIt certificate (mkit.pem)
        options:                 # bind line options
          - accept-proxy
          - defer-accept
      default_backend: admin     # must be the name of a backend - mandatory
    - name: server-in
      bind:
        port: 5672
        mode: tcp
      default_backend: server
  backend:
    - name: admin                # unique
      balance: round_robin       # round_robin|least_conn - default round_robin
      options:                   # backend section options
        - option httpclose
        - cookie JSESSIONID prefix
      bind:
        port: 15672              # container port
        mode: http               # tcp|http - mandatory
        options:                 # server line options
          - cookie A
          - check
    - name: server
      bind:
        port: 5672
        mode: tcp
```

### Ingress rules

A configuration is rejected when:

* there is no `ingress` section, no `frontend` or no `backend`;
* a frontend or backend has no `name`, or names are not unique;
* a frontend `port` is used by another frontend of the service;
* `bind.mode` is missing or is not `tcp` or `http`;
* a frontend has no `port` (`bind.port`);
* `default_backend` does not match a backend name;
* `balance` is not `round_robin` or `least_conn`;
* a backend is not the `default_backend` of at least one frontend;
* a frontend `port` is a range (e.g. `8000-8080`) and the backend it points to has a `port`.

### Frontend

| Field | Required | Description |
|---|---|---|
| `name` | yes | unique frontend name |
| `bind.port` | yes | listening port or range |
| `bind.mode` | yes | `tcp` or `http` |
| `bind.ssl` | no | enables ssl, default `false` |
| `bind.cert` | no | certificate used when ssl is on, default `mkit.pem` |
| `bind.options` | no | options of the `bind` line |
| `options` | no | options of the `frontend` section |
| `default_backend` | yes | backend that receives the traffic |

### Backend

| Field | Required | Description |
|---|---|---|
| `name` | yes | unique backend name |
| `bind.port` | no | container port (blank when used with a frontend port range) |
| `bind.mode` | yes | `tcp` or `http` |
| `bind.options` | no | options of the `server` lines |
| `balance` | no | `round_robin` (default) or `least_conn` |
| `options` | no | options of the `backend` section |

## Resources

The optional `resources` section sets the number of pods, what each one asks for (`requests`) and what it may not pass (`limits`).

```yaml
resources:
  min_replicas: 1      # default 1. Pods are reachable on the internal DNS as '<service_name>.internal'
  max_replicas: 1      # default: min_replicas
  requests:            # what a pod needs: a weight when the host is short of cpu, a soft limit of memory
    cpu: 100m
    memory: 128Mi
  limits:              # what a pod may not pass
    cpu: 250m          # 1000m is one cpu core
    memory: 256Mi      # 256Mi or 1Gi
```

| Field | Default | Description |
|---|---|---|
| `min_replicas` | `1` | pods created for the service |
| `max_replicas` | `min_replicas` | upper bound for replicas. Nothing uses it until the service is autoscaled: a service has `min_replicas` pods, or the number [`mkit scale`](rollouts.md#mkit-scale) asked for (always between the min and the max; `--min` and `--max` change them) |
| `requests.cpu` | none | what a pod needs of cpu, in millicores. It becomes the cpu weight of the container (`cpu-shares`, 1000m is 1024): it counts when the host is short of cpu, and a pod may use more than it asks, up to its limit. It is not a reservation |
| `requests.memory` | none | what a pod needs of memory (`256Mi` or `1Gi`). It becomes the soft limit of the container (`memory-reservation`): the kernel leaves the pod that much when the host runs out of memory. It must not pass `limits.memory` |
| `limits.cpu` | none | cpu limit in millicores |
| `limits.memory` | none | all the memory a pod may use, memory and swap together (`256Mi` or `1Gi`): the pod has no swap on top of it, and past it the container is killed (out of memory) |

### Resource rules

* `min_replicas` and `max_replicas` must be `>= 1` and `min_replicas <= max_replicas`.
* a cpu (limit or request) is `\d+m`, e.g. `250m`. A memory is `\d+Mi` or `\d+Gi` (an `m` is a milli, as it is for the cpu: `256m` is refused, write `256Mi`).
  Plain numbers (`500`) are rejected.
* `limits` and `requests` accept only the keys of the table (`ram` or `memroy` is a `400`, not something ignored), and a
  request must not pass its limit.
* `mkit scale` changes the replicas of a running service with no new version. The definition you update later says its own
  `min_replicas`, and that is the number the service has after the update.
* `limits.memory_swap` is refused (`400`): `limits.memory` is already the total, memory and swap.
* without limits the container runs unconstrained.

The runtime may enforce its own bounds on top of these (e.g. Docker rejects less than `10m` of cpu).

## Autoscale

The optional `autoscale` block says how the number of pods may follow the CPU the pods use, between `min_replicas` and
`max_replicas` (the bounds of [resources](#resources)). It needs `resources.requests.cpu`: the target is a share of it.

```yaml
autoscale:
  target: 70            # % of requests.cpu the average use of the pods should stay at (default 70)
  scale_up:
    window: 30          # seconds to wait before adding pods (default 30; 0 acts on the first recommendation)
  scale_down:
    window: 300         # seconds to wait before removing pods (default 300)
```

| Field | Default | Description |
|---|---|---|
| `target` | `70` | a whole number, 1 or more (over 100 is valid: a pod may use more than it requested) |
| `scale_up.window` | `30` | a whole number of seconds, 0 or more |
| `scale_down.window` | `300` | a whole number of seconds, 0 or more |

A service without the block is not autoscaled. The block is refused (`400`) without `resources.requests.cpu`, with a value
that is not a whole number as above, or with a key that is not in the table. Defining the block is asking for the
autoscaler: a create or an update with it turns it on (unless `min_replicas` and `max_replicas` are the same: there is nothing
to scale), and one without it turns it off. `mkit hpa on|off` and `mkit scale` change it afterwards, until the next update.

## Probes

Optional checks that tell MKIt whether a pod works and can take traffic: `startup` (has it finished starting?),
`liveness` (is it working? it is restarted when not) and `readiness` (can it take traffic? it leaves the proxy while it
cannot).

```yaml
probes:
  liveness:
    type: http          # http | tcp | cmd
    port: 8080
    path: /
    interval: 10
  readiness:
    type: tcp
    port: 8080
```

Every field, the defaults, and what happens when a probe fails: [Probes and the supervisor](probes.md).

## Volumes and environment

```yaml
volumes:
  - volume://mkit_rabbitmq_data:/var/lib/rabbitmq   # a managed volume, created if it does not exist
  - /var/log/rabbitmq/logs:/var/log/rabbitmq        # a host path
  - /etc/rabbitmq/conf:/etc/rabbitmq:ro             # read only, in a host path or in a managed volume
environment:
  RABBITMQ_DEFAULT_USER: admin
  RABBITMQ_DEFAULT_PASS: admin
```

The containers of a service get its `environment` plus the variables of every pod in
[`mkit.pod.environment`](server-configuration.md#variables-of-every-pod). When both define a variable, the one of the
service wins. The environment of a container is fixed when it is created: [`mkit rollout`](rollouts.md#mkit-rollout)
gives new values to the pods that are running.

A value can be a reference to a secret of a vault (`DB_PASS: vault://mkit/secret/db/api#PASS`): the container gets the
secret, and the definition keeps only the reference. See [secrets in a vault](vault.md).

## How a pod leaves

`drain_seconds` and `termination_grace_seconds` set how a pod leaves when it is replaced or removed. They are integers of
0 or more, and a service that does not set them gets the ones of
[`mkit.pod`](server-configuration.md#pod). See [rollouts](rollouts.md#how-a-pod-leaves).

## Tags

`tags` is a list of short labels (`load-test`, `kafka`) to find a group of services:

```yaml
service:
  name: consumer
  tags: [load-test, kafka]
```

A tag is lower case letters, digits, `.`, `-` and `_` (it starts with a letter or a digit), up to 16 characters; a service has up to 10, and
the same tag twice is one. A value that does not follow this is refused (`400`). The tags change nothing in the pods.

`mkit tag <service> <tag>[,<tag>...]` and `mkit untag <service> <tag>[,<tag>...]` add and remove tags with no new version.
`mkit ps --tag <tag>[,<tag>...]` lists the services that have **all** of the tags. The tags are the whole list: an update with a
definition that has no `tags` (or other ones) removes the rest, and says which (`tags removed: ...`), so keep them in the file if they
are to stay.

## Changing a service

`mkit update <service.yaml>` takes the same file with a change (the `name` must be the same). The service gets a new
version and its pods are replaced one at a time, without a cut: see [rollouts](rollouts.md). `mkit get <service>` prints
the definition as the server has it, which is a good start for a change. The dashboard does the same: the **Config** of a
service can be edited and updated there.

`mkit migrate <service.yaml>` converts a definition written for an older version to the current schema.

## See also

[Probes and the supervisor](probes.md) · [Rollouts](rollouts.md) · [Server configuration](server-configuration.md)
