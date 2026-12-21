# MKIt - Micro Kubernetes on Ruby

This is micro kubernetes on Ruby, a simple tool to deploy containers to mimic a (very) minimalistic k8 cluster with a nice REST API.

MKIt is a small container orchestrator: a client (the `mkit` command, the API or the dashboard) submits operations, and
the daemon, `mkitd`, keeps the services and their pods in the state you asked for. It gives each service its own address
and DNS name, routes traffic to it through HAProxy, restarts the pods that die and replaces them without cutting a
request.

It is **simple**: one daemon, one SQLite database and one YAML file per service. Every service
gets its own IP and DNS name, so any container runs on its default port without remapping anything by hand, and probes
and a supervisor keep the pods alive. Docker and rootful Podman are the runtimes; the runtime layer is made to take others.

You may read the [documentation](docs/README.md), or check its [architecture](docs/architecture.md) to see how it works inside.

## Requirements

* Ruby
* HAProxy
* Docker or rootful Podman
* Linux (iproute2 package)

**Note:** in order to have **ssl support**, you must install `openssl-dev` package (e.g. `libssl-dev` on Ubuntu) prior to install MKIt gem, due to `eventmachine` gem native extensions.

## Install

This is a simple ruby gem, so to install execute:
```
# gem install mkit
```

There are two other ways to have a server:

* **A container** with `mkitd` and HAProxy, kept running by daemontools: the `Dockerfile` of the repository, see [Running in a container](docs/container-image.md).
* **A VM on a Mac** (no Linux needed): a [Lima](https://lima-vm.io) file, `docs/lima/mkit-ubuntu.yaml`, makes an Ubuntu VM with rootful Podman and
  MKIt installed from its gem (`mkitd` and HAProxy under daemontools, the complete configuration in `/etc/mkit`, and the `svc-start`, `svc-stop`,
  `svc-restart` and `svc-status` commands). See [On a Mac: a VM with Lima](docs/container-image.md#on-a-mac-a-vm-with-lima).

## Quick start

```
# mkitd -c /etc/mkit        # first time: copies the default configuration there and exits, so you can review it
# mkitd -c /etc/mkit        # starts the server (needs root: it manages a network interface and HAProxy)

$ mkit init                 # prints your client id: add it to `clients` in /etc/mkit/mkit_config.yml (see Authorization)
$ mkit create samples/apps/httpbin.yml   # a service (from a clone of the repo: see samples/apps, and Service definition below)
$ mkit ps
```

The details of each step are in the sections that follow.

## Server

### [Configuration](docs/server-configuration.md)

Start the server with `mkitd -c /etc/mkit`. The first time, [the default server configuration](config) is copied to that directory and the daemon exits, so you can review it before it starts.
Without `-c` (and without `-e`) the daemon uses the `config/` directory of the gem, which is meant for development.

The server will be available by default on `https://localhost:4567` but you can configure server startup parameters on `/etc/mkit/mkitd_config.sh`

```
# /etc/mkit/mkitd_config.sh
#
# mkitd server options (for systemd unit | daemontools)
#
OPTIONS=""
# e.g. OPTIONS="-b 0.0.0.0"
```
HAProxy config directory and control commands are defined on [mkit_config.yml](config/mkit_config.yml)

```
# /etc/mkit/mkit_config.yml - mkit server configuration file. 
mkit:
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
  container:
    runtime: docker # container runtime: docker (default) or podman
    socket: /var/run/docker.sock # runtime API unix socket (default: the runtime's default socket)
  database:
    env: development
  clients:
    - id: client_1_id
    - id: client_2_id
    - ...
```

You must configure `haproxy` to use config directory. for example on Ubuntu:

```
# /etc/default/haproxy

# Change the config file location if needed
CONFIG="/etc/haproxy/haproxy.d"

```

### [Authorization](docs/server-configuration.md#authorization)

To access MKIt server API, you must add each client `id` to server configuration:

**Security:** this file has the ids of the clients that may use the API: keep it readable by its owner only (`chmod 600`).
`mkitd` creates it that way, and at startup it warns about the files that hold secrets (this one, `mkit.key` and `mkit.pem`) when other users can read them.

```
# /etc/mkit/mkit_config.yml - mkit server configuration file. 
mkit:
...
  clients:
    - id: client_1_id
    - id: client_2_id
    - ...
```

### [Container runtime](docs/architecture.md#container-runtime)

MKIt talks to the container runtime through an abstraction (`mkit.container.runtime` and `socket` in `mkit_config.yml`).
Docker and rootful Podman are implemented (see [Container runtimes](docs/container-runtimes.md)), and the layer is made to take others.

### Running

The `mkitd server daemon` requires `root` user (due to `ip` and `haproxy`).
After installing the gem, server and client will be available on host.
```
# mkitd  --help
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

To run it as a service, see the samples for [systemd](samples/systemd) and [daemontools](samples/daemontools) (`samples/daemontools/install` sets it up on Debian and Ubuntu: the helpers, the services of `mkitd` and HAProxy, and the complete configuration).

## Client

### [Configuration](docs/client.md#configuration)

**Security:** `~/.mkit/mkitc_config.yml` has your client id (`my_id`), which is the key to the server API: keep it readable by you only (`chmod 600`; `mkit` creates it that way) and do not share it or put it in git.

On `mkit` first call, default configuration will be copied to `$HOME/.mkit` with `local`default profile set.

You must call `mkit init` to initialize client configuration.

Client identification key (`my_id`) will be generated, printed out to console and saved to the client's configuration file.

You may edit the local configuration file to add more servers and change active profile with `$mkit profile set <profile_name>`, e.g. `$mkit profile set server_2`

```
# ~/.mkit/mkitc_config.yml
mkit:
  local: 
    server.uri: https://localhost:4567
  server_2:  # you can add more servers. change the client active profile with mkit profile command
    server.uri: https://192.168.29.232:4567
my_id: unique_id # this id is generated running mkit init
```

### [Command line](docs/client.md#command-line)

`mkit` is the client of the server. The commands you will use most:

| | |
|---|---|
| `mkit ps [service]` | the services with their pods |
| `mkit create` / `update <service.yaml>` | create a service, change it |
| `mkit start` / `stop` / `restart <service>` | start, stop and restart a service |
| `mkit rollout <service>` | replace every pod by a new one, without a cut |
| `mkit scale <service> [replicas] [--min n] [--max n]` | change the number of pods and their bounds, with no new version |
| `mkit hpa <on\|off\|status> <service>` | the [autoscaler](docs/autoscaling.md) of a service |
| `mkit rm-pod <service> <pod> [-k]` | remove a pod without a cut (`-k` or `--kill`: now) |
| `mkit logs <service> [-f]` | the logs of a pod |
| `mkit exec <service> -- <command>` | run a command in a pod |
| `mkit vault set\|get\|ls\|rm\|test <vault://...>` | the secrets of a vault, see [secrets](docs/vault.md) |
| `mkit rm <service>` | remove a service |

`mkit help` lists them all, and `mkit help <command>` explains one. More in [Command line](docs/client.md#command-line).

```
$ mkit ps
ID  NAME     ADDR           PORTS    STATUS   PODS
1   httpbin  10.210.198.10  http/80  RUNNING  2/2
      3f1a9c27d0b1  RUNNING  ready  172.17.0.4  restarts=0  age=1h  up=1h
      b84e5a6d92c3  RUNNING  ready  172.17.0.5  restarts=0  age=1h  up=1h
```

`httpbin` answers on `10.210.198.10:80`. `PODS` is the number of ready pods over the total.

## Services

### [Service definition](docs/service.md)

```
service:
  name: httpbin                  # unique. Also its DNS name
  image: mccutchen/go-httpbin    # container image
  ingress:                       # how traffic gets in, through HAProxy (required)
    frontend:
      - name: http-in
        bind: { port: 80, mode: http }
        default_backend: server
    backend:
      - name: server
        bind: { port: 8080, mode: http }   # the port of the container
  resources:                     # optional: replicas, cpu and memory limits
    min_replicas: 2
    limits: { cpu: 250m, memory: 256Mi }
  probes:                        # optional: tells MKIt when a pod works and can take traffic
    readiness: { type: http, port: 8080, path: / }
```

More examples, ready to use (httpbin, postgres, mongo, redis, rabbitmq, kafka, rustfs, nexus...): [samples/apps](samples/apps).

### [Updates and rollouts](docs/rollouts.md)

`mkit update` gives a service a new version and replaces its pods one at a time: a new pod has to be ready before the old
one leaves the proxy, and the old one keeps serving what it has for `drain_seconds` before it is stopped. `mkit rollout
<service>` does the same without changing the definition, to give new values to pods that are running (for example the
variables every pod gets in `mkit.pod.environment`). A `mkit stop` in the middle of a rollout stops it.

### [Probes and self-healing](docs/probes.md)

A service may define `startup`, `liveness` and `readiness` probes (`http`, `tcp`, or a command inside the container). A
pod that is not ready stays out of the proxy, and when a container dies the supervisor starts it again, with a growing
wait between attempts. `mkit ps` shows the phase of each pod (`RUNNING`, `STARTING`, `RESTARTING`, `FAILED`...).

### [Secrets in a vault](docs/vault.md)

A variable of a service may refer to a secret of OpenBao or HashiCorp Vault: `DB_PASS: vault://mkit/secret/db/api#PASS`.
The definition keeps only the reference; the value is read when the container is created and is never saved (not in the
database, a log or an error). The vaults are set in `mkit.vault` of the server configuration, and `mkit vault set|get|ls|rm|test`
reaches them from the command line. [`samples/vault`](samples/vault) runs OpenBao as a service of mkit.

## [JSON API and web dashboard](docs/api.md)

`mkitd` serves a dashboard at `/ui/` (for example `https://<server>:4567/ui/`): the services with their pods and status
(create, start / stop / restart / roll out, scale, switch the autoscaler, edit and remove), the images, volumes, containers and networks of
the runtime and what uses them, the cpu and memory of the server, the health of the daemon loops, and the database (where it is, what it
holds, and a warning when it would not survive a reboot). It is read from the JSON API (`/api/v1`, see [docs/api.md](docs/api.md)).

* **Services:** **Create service** takes a definition pasted or from a file. The arrow of a row has **Pods**, **Details** (what the service
  asked for: the requests and limits of cpu and memory, the replicas and the volumes) and **Config** (the definition, editable: saving it is
  an update), and Remove. The **HPA** column is a switch that turns the [autoscaler](docs/autoscaling.md) of the service on and off.
* **Images and volumes** can be removed one by one (from the arrow of their row) or pruned ("Prune unused" lists what goes
  and asks first). The runtime only knows containers, so the prune of mkit only takes what no container and no service of
  mkit needs: the volume of a service is never removed, even a stopped one, and the image of a stopped service only by
  hand, after a confirmation.
* **Containers:** the arrow of a row opens Start / Stop / Remove for that container, whether mkit created it or not (a pod
  that is stopped or removed this way is started or created again). "Prune orphans" removes the stopped containers that
  mkit created (they carry the label `mkit.managed=true`) and no pod owns any more.
* **Networks:** the networks of the runtime and the services that run in each. The arrow shows the containers attached,
  and a network can be removed (the runtime refuses one that has containers) or pruned when it is empty and no service
  needs it.
* **Inspect:** the arrow of a container, image, volume or network has **Operations** (what is above) and **Inspect**: what the runtime says of it,
  as it says it (JSON; the environment of a container is in it). The page stops redrawing while one is open, to be read.
* **Search and links:** the title of a text column is a field that filters the rows (the columns filter together), and the services
  that own an image, a volume, a network or a container, a pod and a volume of a service are links to their row (`#/services/3`).

The page asks for a client key once (the client id that `mkit init` made, the same one the
CLI uses) and keeps it in the browser; the page itself loads without it, the data does not.

## Development

* build the gem
  * `rake package`
* console
  * `rake console`
* how it works inside, where the code is and how to add a runtime: [Architecture](docs/architecture.md)
* tests
  * `make test`: the specs (fast, no Docker) and, when `node` is installed, the tests of the dashboard (`spec/ui`, `node --test`)
  * `make integration`: the Docker runtime against a real daemon (`docker:dind`, isolated from the host's)
  * `MKIT_SSH=user@host make system-test`: a real `mkitd` with its HAProxy and Docker, with requests going through
    the proxy while pods are replaced, stopped and updated (see [integration/system](integration/system/README.md))

# Contributing

Pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md) (how to set it up, where things are, what a change has, and how to send it).

# Thanks

For my kids. :) 
