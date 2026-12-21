# Container runtimes

MKIt drives the containers through the API of a runtime, over a unix socket (never through a command line). Which one
is chosen by `mkit.container` in [`mkit_config.yml`](server-configuration.md); a machine uses **one** runtime, and it
only sees the containers of that runtime.

| `container.runtime` | default `container.socket` | |
|---|---|---|
| `docker` (default) | `/var/run/docker.sock` | Docker Engine |
| `podman` | `/run/podman/podman.sock` | rootful Podman, through its Docker compatible API |

## Podman

Tried with Podman 4.9.3 (Ubuntu 24.04, netavark, crun, cgroup v2).

```yaml
mkit:
  container:
    runtime: podman
    socket: /run/podman/podman.sock
```

What it needs:

* **Rootful.** `mkitd` runs as root, and so must Podman. A rootless Podman gives a container an address that only
  exists inside its own network namespace: HAProxy and the DNS server of MKIt could not reach the pods. Rootless is
  not supported.
* **`podman.socket` active** (`systemctl enable --now podman.socket`). Nothing else is installed: MKIt talks HTTP to
  the socket, the `podman-docker` package is not needed.
* A user that is not root and wants to read the socket (the system tests of the repository do) needs the socket to be
  group readable, for example with a drop-in `/etc/systemd/system/podman.socket.d/override.conf`:

  ```ini
  [Socket]
  SocketGroup=docker
  SocketMode=0660
  DirectoryMode=0755
  ```

What changes, and how MKIt hides it from the rest of the code:

| Podman | MKIt |
|---|---|
| a container in the default network has its address under `podman`; the list of networks (and a service: `network: bridge`) call that network `bridge` | the address is given under both names. A `default_network` other than `podman` in `containers.conf` is not supported |
| a removed container sends `remove` (Docker: `destroy`), plus `init` and `cleanup` | `remove` is read as `destroy` |
| no network `connect` event | not needed: the container already has its address when its `start` event arrives (checked by `integration/container/events_spec.rb`) |
| images are named in full (`docker.io/library/alpine:3.20`) | they are listed as a service writes them (`alpine:3.20`). A short name in a service is left to Podman, which looks for it among its local images (also the ones that exist only here, `localhost/app:1`) and pulls it from `docker.io` |
| the log driver is journald: no log file (`LogPath` is empty) | no file to truncate; `mkit logs` reads the logs through the API |
| a container killed for its memory limit ends with exit code 137, without `OOMKilled` and without an `oom` event | it shows as a pod that died with 137 |
| `/system/df` gives neither the driver nor the mountpoint of the volumes | driver `local`, no mountpoint |
| a network has a DNS of its own (aardvark-dns), the nameserver of its containers, and the server given to a container only gets the names with two labels or more | the networks MKIt makes have no DNS of Podman (`dns_enabled: false`): the container asks the DNS of MKIt itself, so `web` and `web.internal` resolve, in any network. A network made by an older MKIt keeps it: the log says so once, and the services on it only resolve `<service>.internal`. Stop them, remove the network (`podman network rm`) and MKIt makes it again |

The names `DOCKER_STORAGE` and `DOCKER_BUILD` are the same with Podman, and so is the `volume://` of a service definition (a
managed volume; `docker://` is the name it had, and is still accepted): they are the format of the service, not the name of a
runtime.

Not supported: rootless Podman, and Docker and Podman at the same time on one `mkitd`.

## Checking a runtime

* `make test` needs no daemon. The payloads of each runtime that the specs read were recorded from a real daemon
  (`spec/fixtures/<runtime>/`, see the README of each).
* `integration/container` runs against a real daemon: `MKIT_RUNTIME=podman MKIT_SOCKET=/run/podman/podman.sock` (on the
  host that has Podman) or `make integration` (Docker, in a container).
* [`integration/system`](../integration/system/README.md) runs against a real `mkitd`; `MKIT_ENGINE=podman` says which
  runtime that `mkitd` uses.

Adding another runtime: see [Architecture](architecture.md#adding-a-runtime).
