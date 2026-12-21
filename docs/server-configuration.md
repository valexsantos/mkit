[← README](../README.md) · [Documentation](README.md)

# Server configuration

Everything `mkitd` reads at startup, and the few things it reads again while it runs.

## Where the configuration is

`mkitd` needs a directory with `mkit_config.yml`, `database.yml` and `mkitd_config.sh`. Which one depends on how it runs:

* with **`-c <dir>`** it uses that directory. The default configuration is copied there the first time, and the daemon
  exits asking you to review it before the next start (`mkitd -c /etc/mkit`);
* with **`-e <env>`** other than `development` it uses `/etc/mkit`;
* with neither (`development` is the default) it uses the `config/` directory of the gem.

## Database

`database.yml` says where the SQLite file is. The default is `/var/lib/mkit/development.sqlite`, and `mkitd` creates the
directory if it does not exist. The file is copied to the configuration directory only the first time: an installation
that has an older `database.yml` pointing to `/tmp` keeps it, and loses its services, pods and leases at every reboot
(`/tmp` is cleaned). Change the path there (and move the file, if it is worth keeping) to fix it.

When it starts, `mkitd` also removes from the HAProxy `config_dir` the configs of services that are not in the database
(it logs each one): they bind an address that nobody brings up, and HAProxy would not start with them.

## Daemon options

```
Usage: mkitd [options]
    -c config-dir                    set the config dir (default is /etc/mkit)
    -p port                          set the port (default is 4567)
    -b bind                          specify bind address (e.g. 0.0.0.0)
    -o addr                          alias for bind option
    -e env                           set the environment (default is development)
        --no-ssl                     disable ssl - use http for local server. (default is https)
        --ssl-key-file PATH          Path to private key (default mkit internal)
        --ssl-cert-file PATH         Path to certificate (default mkit internal)
```

The server answers on `https://localhost:4567`. To run it as a service, put the options in `mkitd_config.sh`
(`OPTIONS="-b 0.0.0.0"`); see the [systemd](../samples/systemd) and [daemontools](../samples/daemontools) samples.
The daemon needs `root`: it manages the network interface and HAProxy.

## `mkit_config.yml`

The sections `watchdog`, `workflow`, `jobs` and `pod` are optional, and so is every key inside them: a key that is
missing keeps the value shown here. An invalid value (not an integer, below the minimum) stops the daemon at
startup and names the key.

```yaml
mkit:
  name: mkit                         # optional, up to 8 lowercase letters or digits
  my_network:
    ip: 10.210.198.1
  haproxy:
    config_dir: /etc/haproxy/haproxy.d
    ctrl:
      start:   systemctl start   haproxy
      stop:    systemctl stop    haproxy
      reload:  systemctl reload  haproxy
      restart: systemctl restart haproxy
      status:  systemctl status  haproxy
      bin: /usr/sbin/haproxy
  container:
    runtime: docker                  # or podman, see container-runtimes.md
    socket: /var/run/docker.sock     # podman: /run/podman/podman.sock
  database:
    env: development
  watchdog:                          # see below
  workflow:
  jobs:
  pod:
  clients:
    - id: client_1_id
```

| key | |
|---|---|
| `name` | names this MKIt on the machine (`mkit` by default): the interface is `<name>0`, the interfaces of the services are `v<name><n>`, and it is the network of the pods that do not name one. 1 to 8 lowercase letters or digits, starting with a letter; anything else stops the daemon at startup. Choose it **before the first start**: a database that already has services keeps the name it was made with |
| `my_network.ip` | address of the host interface; the services get addresses in this network (`10.210.198.0/24` by default) |
| `haproxy.config_dir` | where MKIt writes the HAProxy configuration of each service |
| `haproxy.ctrl.*` | the commands that control HAProxy |
| `container.runtime` / `container.socket` | the [container runtime](container-runtimes.md) (`docker` or `podman`) and its API socket |
| `database.env` | the environment of `database.yml` to use |
| `clients` | the ids of the clients allowed to use the API. **Read again on every request**: adding one needs no restart |
| `tls.names` | names or addresses to add to the certificate of the server (see [the certificate](#the-certificate)), read when it is made |
| `tls.validity_days` | how many days the certificate of the server is valid, a whole number of 1 or more; `3650` (10 years) without it. Read when it is made |

### HAProxy

HAProxy must load the configuration directory. On Ubuntu:

```
# /etc/default/haproxy
CONFIG="/etc/haproxy/haproxy.d"
```

A service only has a HAProxy file while it has at least one ready pod.

The directory also has `0000_defaults.cfg`, the global settings and two sets of defaults that every service takes, by the mode
of each of its frontends and backends (`from mkit-http` or `from mkit-tcp` in its file). `mkitd` installs it when it is missing.
You can tune it (a timeout, the log); `mkitd` only replaces one that does not have `defaults mkit-http`, the one of an older
version, and keeps it as `0000_defaults.cfg.previous` (HAProxy reads `*.cfg` only). It needs HAProxy 2.4 or later (named
defaults).

| | `mkit-http` | `mkit-tcp` |
|---|---|---|
| log | `option httplog` | `option tcplog` |
| `timeout client`, `timeout server` | 30 s | 1 h (a database session is idle for long) |
| `timeout tunnel` (websocket, server sent events) | 1 h | |
| TCP keepalive (`option clitcpka`, `option srvtcpka`) | | on |
| `timeout connect`, `http-request`, `http-keep-alive` | 5 s, 10 s, 10 s | 5 s |
| on a failed connection | `option redispatch`, `retries 3` | the same |
| health check of the servers | `check inter 3s fall 3 rise 2` (a TCP connect; `no-check` in the options of a backend turns it off) | none; `check` in the options of a backend turns it on (`inter 3s fall 3 rise 2`) |

A service that needs other values puts them in the `options` of its backend (`timeout server 5m` for a slow API). The log goes to
syslog (`log /dev/log local0 info err`: what HAProxy calls an emergency, like "backend has no server available", is capped at `err`, because journald broadcasts an emergency to every terminal), where Ubuntu keeps it in `/var/log/haproxy.log`; the container image logs to its standard output.

The statistics and the metrics of HAProxy are in `127.0.0.1:8404` (`/` and `/metrics`, in the Prometheus format), not in the port of a
service.

### Authorization

**Security:** `mkit_config.yml` has the ids of the clients that may use the API, and `mkit.key` the private key. `mkitd` creates
the configuration directory with `700`, these files with `600`, and warns at startup about any of them (`mkit_config.yml`,
`mkit.key`, `mkit.pem`) that other users can read: `chmod 600` them.

To use the API, add the `id` of each client to `clients`. The id is the one `mkit init` prints (see
[client configuration](client.md#configuration)):

```yaml
mkit:
  clients:
    - id: client_1_id
    - id: client_2_id
```

### Watchdog

The probes and the supervisor, see [probes](probes.md).

```yaml
mkit:
  watchdog:
    tick: 1               # seconds between the runs of the probes that are due
    backoff_base: 5       # a dead pod waits base * 2^(n-1) seconds before its n-th restart (the first is immediate)
    backoff_max: 300      # ... at most this long
    stable_after: 600     # a restarted pod that stays live this long starts its backoff over
    probes:               # for what a probe of a service does not say (copied into it when the service is created or updated)
      interval: 10
      timeout: 2
      failure_threshold: 3
      success_threshold: 1
      initial_delay: 0
```

### Workflow

The creation, replacement and removal of pods run as durable workflows: an execution survives a restart of the
daemon.

```yaml
mkit:
  workflow:
    retention_days: 7     # finished runs are kept this long
    timer_interval: 5     # seconds between the checks for expired waits and due retries
    ready_timeout: 300    # a rollout waits this long for the new pod to be ready
    defaults:             # for the steps that nothing else configures
      retries: 0          # extra attempts after the first one
      backoff: 5          # seconds before the first retry, doubled on each attempt
    steps:                # one step of one workflow (create_pod, replace_pod, destroy_pod); it wins over the rest
      create_pod:
        run_container: { retries: 2, backoff: 10 }
```

### Jobs

```yaml
mkit:
  jobs:
    interval: 10          # seconds between looks at the queue when nothing wakes it (a new job does)
    threads: 4            # jobs that run at the same time: of different services. The jobs of one service run in turn
```

### Collector

What reads the CPU and memory of the running pods into memory, for [`GET /metrics`](metrics.md#what-the-pods-use):

```yaml
mkit:
  collector:
    interval: 15            # seconds between the readings of the pods
    window: 120             # seconds of readings kept for each container (memory only: nothing is written to the database)
    rate_window: 60         # about this many seconds the CPU in use is averaged over (two intervals at least): a shorter peak is spread out
```

Where the CPU throttling comes from depends on the runtime ([metrics](metrics.md#cpu-throttling)): there is nothing to set.

### HPA

What decides how many pods a service has from the CPU they use ([autoscaling](autoscaling.md)); the target and the
windows are the service's own (the [`autoscale`](service.md#autoscale) block):

```yaml
mkit:
  hpa:
    interval: 15        # seconds between the decisions
    tolerance: 10       # % around the target inside which nothing changes (a target of 70 acts above 77)
    warmup: 60          # seconds a pod is ready before its CPU counts
```

### Pod

What every pod gets, and how it leaves ([rollouts](rollouts.md#how-a-pod-leaves)):

```yaml
mkit:
  pod:
    drain_seconds: 5              # a pod leaves the proxy this long before it is stopped (0 = no drain)
    termination_grace_seconds: 5  # time to exit after the stop signal, then it is killed (0 = killed at once)
    environment:                  # variables of every pod, see below
      OTEL_EXPORTER_OTLP_ENDPOINT: http://otel-collector:4317
```

A service sets its own `drain_seconds` and `termination_grace_seconds` in its [definition](service.md#fields), and they win.

#### Variables of every pod

`mkit.pod.environment` has the variables that every pod gets, so that they are not repeated in each service. The first
use is OpenTelemetry:

```yaml
mkit:
  pod:
    environment:
      OTEL_EXPORTER_OTLP_ENDPOINT: http://otel-collector:4317
      OTEL_SERVICE_NAME: ${service.name}
      OTEL_RESOURCE_ATTRIBUTES: service.name=${service.name},service.version=${service.version},service.instance.id=${pod.name}
```

* The file is **read when a container is created**: no restart of `mkitd` is needed.
* A variable in the `environment` of a service **wins** over the one here.
* The environment of a container is fixed when it is created, so a pod that is running keeps what it has, and a restart does
  not change it. Run [`mkit rollout <service>`](rollouts.md#mkit-rollout) to give new values to the pods of a service.

##### What a value can use

A value can have placeholders, written `${...}`, which are replaced by what they name when the container is created.
**These three are the only ones**:

| placeholder | replaced by | for example |
|---|---|---|
| `${service.name}` | the name of the service the pod belongs to | `httpbin` |
| `${service.version}` | the version of the service: `1` when it is created, and one more with each `mkit update` or `mkit rollout` | `3` |
| `${pod.name}` | the name of the pod, which is also the name of its container. A pod that is replaced has a new one | `3f1a9c27d0b1` |

So `service.instance.id=${pod.name}` gives every pod of a service its own value, and `${service.name}` the same one to all
of them.

Anything else between `${` and `}` (`${pod.ip}`, `${service.image}`...) is an error, and the pod is not created; the
message says which variable and which name. A value is text, a number or `true`/`false`; the name of a variable must be a
valid one (letters, digits and `_`, not starting with a digit). There is no escape for a literal `${`.

The `environment` of a **service** is not expanded: there a `$` is just a `$`.

### Vault

The vaults a service may refer to (`vault://<name>/...`): one block per name, with `address`, a `token` or `token_file`,
and optionally `kv_version` (1 or 2, default 2), `ca_file`, `insecure` (`true` accepts a certificate that is not trusted, like `curl -k`; default `false`) and `timeout` (seconds, default 5). A change in the file is read on the next use, without restarting the daemon (the `MKIT_VAULT_*` variables are fixed when the daemon starts). See [secrets in a
vault](vault.md). There is none by default.

```yaml
mkit:
  vault:
    mkit:
      address: http://127.0.0.1:8200
      token_file: /etc/mkit/vault.token
```

### The certificate

The first time it runs, `mkitd` makes a self-signed certificate (`mkit.crt`, with `mkit.key`, and `mkit.pem` for HAProxy) that is
valid for 10 years (`tls.validity_days`, 3650 by default). Its `subjectAltName` has the address of `my_network.ip`, `localhost`, `127.0.0.1`, the host name and the
names in `tls.names`, so that a client that verifies it can connect by any of them:

```yaml
mkit:
  tls:
    names: [mkit.example.com, 203.0.113.7]   # where the server is reached from outside
    validity_days: 3650                      # 10 years
```

A client that verifies the certificate (Prometheus, `curl --cacert`) trusts that same file (`ca_file: mkit.crt`) and refuses it
if the address it connects to is not among the names, or if it has expired. At startup `mkitd` warns when the certificate has
expired, expires in 30 days, or has no `subjectAltName` (a certificate made by an older MKIt). It never replaces one, and `tls.validity_days` only counts when it is made: to make a
new one, remove `mkit.crt`, `mkit.key` and `mkit.pem` from the configuration directory and restart (whoever trusts the old one
has to trust the new one).

## Environment variables

Every key of `mkit_config.yml` can also be set by an environment variable of the daemon, which is how a container is
configured with `-e`, with no file to mount. The name is `MKIT_` and the path of the key under `mkit:`, in upper case,
joined by `_`:

| Variable | Key |
|----------|-----|
| `MKIT_NAME=blue` | `name` |
| `MKIT_MY_NETWORK_IP=10.211.198.1` | `my_network.ip` |
| `MKIT_HAPROXY_CTRL_RELOAD="systemctl reload haproxy"` | `haproxy.ctrl.reload` |
| `MKIT_POD_TERMINATION_GRACE_SECONDS=30` | `pod.termination_grace_seconds` |
| `MKIT_WORKFLOW_STEPS_CREATE_POD_RUN_CONTAINER_RETRIES=2` | `workflow.steps.create_pod.run_container.retries` |
| `MKIT_POD_ENVIRONMENT_OTEL_EXPORTER_OTLP_ENDPOINT=http://otel:4317` | `pod.environment.OTEL_EXPORTER_OTLP_ENDPOINT` |
| `MKIT_VAULT_MKIT_ADDRESS=http://v:8200` | `vault.mkit.address` (the name of the vault is what comes before the field) |
| `MKIT_CLIENTS=id1,id2` | `clients` (a list of ids, which replaces the list of the file) |

- **Precedence:** environment, then the file, then the defaults. A key the environment does not set keeps what the file says.
- **Values:** a number is an integer, `true` a boolean, `[a, b]` a list; the keys that hold text (`name`, addresses, paths,
  commands) stay text, whatever they look like. An empty variable is ignored. A value the validation of a key refuses
  (`MKIT_JOBS_THREADS=abc`) stops the daemon at startup, as it does in the file.
- **`_` is also part of the names** (`my_network`), so a name is resolved against the keys that exist. A variable that fits no
  key (a typo: `MKIT_MY_NETWORK_IPP`) or fits two is **ignored, and `mkitd` warns about it at startup**; it is never guessed.
  Other `MKIT_*` variables (`MKIT_SOCKET`, `MKIT_RUNTIME`, used by the tests and scripts) warn the same way and do no harm.
- **`pod.environment`:** what follows the name of the map is the name of the pod variable, as written (upper and lower case kept).
- **The pods never inherit the environment of the daemon.** A pod gets only `mkit.pod.environment` and the `environment` of its
  service, so the client ids never reach an application.
- The environment is read **once, when `mkitd` starts**: changing a variable means restarting the daemon. A running pod keeps the
  variables it has; a [rollout](rollouts.md) applies the new ones.
- Command line options, the `mkit` client and files such as `*_FILE` are not covered.

## See also

[Client configuration](client.md#configuration) · [Container runtimes](architecture.md#container-runtime) ·
[Probes](probes.md) · [Rollouts](rollouts.md)
