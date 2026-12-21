[← Documentation](README.md)

# Running MKIt in a container

The repository has a `Dockerfile`: one image with `mkitd` and HAProxy, kept running by [daemontools](https://cr.yp.to/daemontools.html)
(`svscan` is the main process; there is no systemd). If `mkitd` or HAProxy dies, it is started again.

```
podman build -t mkit .
podman run -d --name mkitd --network host \
  --cap-add NET_ADMIN --device /dev/net/tun \
  -v /run/podman/podman.sock:/run/podman/podman.sock \
  -v mkit-etc:/etc/mkit -v mkit-data:/var/lib/mkit -v mkit-logs:/var/log/mkit -v mkit-haproxy:/etc/haproxy/haproxy.d \
  -e MKIT_CLIENTS=<the id of your client> \
  mkit
```

`MKIT_CLIENTS` is the id that `mkit init` made for your client (see [client configuration](client.md#configuration)). Without
it nobody can use the API.

The same with Compose (Podman or Docker), from the repository:

```
MKIT_CLIENTS=<the id of your client> podman compose -f docker/compose.yml up -d --build
```

[`docker/compose.yml`](../docker/compose.yml) has the options below and the three volumes. For Docker also set
`MKIT_CONTAINER_RUNTIME=docker` and `MKIT_CONTAINER_SOCKET=/var/run/docker.sock`.

## What the container needs

It is not a sandbox: MKIt gives every service an address on a network interface of the host, and that cannot be done from
inside a container's own network.

| | |
|---|---|
| `--network host` | `mkit0` and the services' addresses are created in the network namespace of the machine, and HAProxy binds them |
| `--cap-add NET_ADMIN`, `--device /dev/net/tun` | to create and address the interfaces (`ip tuntap`, `ifconfig`) |
| the socket of the **rootful** runtime | the pods are containers of that runtime; rootless is not supported (see [container runtimes](container-runtimes.md)) |
| `--security-opt label=disable` | only where SELinux is enforcing, so that the container may use the socket |

So the container runs as root of the machine. What it saves is installing Ruby and HAProxy there, not the privileges.

## Configuration

Configure it with `-e`: every key of `mkit_config.yml` has a variable (see [environment variables](server-configuration.md#environment-variables)),
and a variable wins over the file.

```
-e MKIT_CLIENTS=id1,id2          # the clients that may use the API
-e MKIT_NAME=blue                # a second MKIt on the same machine
-e MKIT_MY_NETWORK_IP=10.211.198.1
-e MKIT_POD_ENVIRONMENT_OTEL_EXPORTER_OTLP_ENDPOINT=http://collector:4317   # a variable for every pod
```

The first start copies `docker/mkit_config.yml` to `/etc/mkit` when there is no `mkit_config.yml` there. It differs from
`config/mkit_config.yml` in `haproxy.ctrl`, which drives HAProxy through daemontools (`svc`, `svstat`, and `kill -USR2` for
the reload) instead of `systemctl`, and in the runtime (Podman). A variable of the container overrides what that file says, so
you only edit it for what has no variable. To use an existing configuration, keep that `ctrl` block.

- The client ids are secrets, and `-e` is visible to whoever can run `podman inspect` on the machine. `--env-file` with a file
  only you can read keeps them out of your shell history.
- The variables are read when the container starts: changing one means starting the container again (the volumes keep the
  rest). A running pod keeps the variables it has; a rollout applies the new ones.
- A mistyped variable is ignored and logged: look for `is ignored` in the log of the container.
- A pod never gets the environment of the container, only `MKIT_POD_ENVIRONMENT_*` and its service's own.

The four volumes hold the configuration and the certificate (`/etc/mkit`), the database (`/var/lib/mkit`), the logs
(`/var/log/mkit`) and the HAProxy configurations of the services (`/etc/haproxy/haproxy.d`).

## On a Mac: a VM with Lima

MKIt needs Linux and a rootful runtime, which a Mac does not have. A small VM does, and [Lima](https://lima-vm.io) makes one. It
works like a Podman machine, but the VM gets an address the Mac can reach and mounts the directories you choose. Nothing here
needs `sudo` on the Mac.

```
brew install lima
limactl start --name=mkit --mount-only ~/workspace:w docs/lima/mkit-ubuntu.yaml
```

[`docs/lima/mkit-ubuntu.yaml`](lima/mkit-ubuntu.yaml) makes an Ubuntu 24.04 VM (2 CPUs, 4 GiB, 20 GiB; the disk grows as it is used)
with rootful Podman (4.9) and `podman-compose`, and forwards the socket of Podman to the Mac. `~/workspace` is mounted writable
at the same path as on the Mac, and `vzNAT` gives the VM an address that the Mac reaches
(`limactl shell mkit ip -4 -br addr show lima0`). `limactl stop mkit` stops it, `limactl delete mkit` removes it. For a Fedora VM
use `template:podman-rootful` in place of the file.

The client runs on the Mac. Make its id first (see [client configuration](client.md#configuration)), and give it to the server:

```
mkit init      # prints the id of your client
```

Run the image from a checkout of the repository, which the VM sees at the same path. `limactl shell` does not pass your
environment to the VM, so give the variable inside it, and the full path of your checkout (`sudo` runs in the VM, as root):

```
limactl shell mkit sudo env MKIT_CLIENTS=<the id of your client> sh -c \
  'cd /Users/you/workspace/mkit && podman compose -f docker/compose.yml up -d --build'
```

Then set the address of the VM (`lima0` above) as the server of a profile in `~/.mkit/mkitc_config.yml`
(`server.uri: https://<address>:4567`) and use `mkit` as usual.

Without the image, the same Lima file has already installed MKIt in the VM, from its gem: `mkitd` and HAProxy run under
daemontools (`svscan` is a systemd unit), the complete configuration is in `/etc/mkit` (add the id of your client to
`clients`), and `svc-status`, `svc-start`, `svc-stop` and `svc-restart` control them (`sudo svc-restart mkitd`). The files are in
[`samples/daemontools`](../samples/daemontools); `install` there does it on any Debian or Ubuntu with `daemontools` and `haproxy`.

### The socket on the Mac

The socket of the VM is forwarded to the Mac, at `~/.lima/mkit/sock/podman.sock`. If the Mac has the `podman` command, or
anything that speaks the Docker API (the socket answers that API too), the VM is a runtime for them:

```
podman system connection add lima-mkit unix://$HOME/.lima/mkit/sock/podman.sock
podman --connection lima-mkit ps                     # or make it the default: podman system connection default lima-mkit
export DOCKER_HOST=unix://$HOME/.lima/mkit/sock/podman.sock   # for the docker command and the tools that use it
```

Images, containers and the volumes that a container makes for itself (like the data of a database image) live on the disk of the
VM, not on the Mac: `limactl delete` removes them, and `podman system df` shows what they use. A `-v` with a path is resolved in
the VM: a path inside a mounted directory is the disk of the Mac, one that the VM does not have (`/Users/you/other`, when only
`~/workspace` is mounted) is refused. The services get their addresses on the VM (`10.210.198.0/24` by default), not on the Mac.

### Instead of the Podman machine

The Podman machine of the Mac mounts `/Users`, `/private` and `/var/folders`, so a `-v` with any path of the Mac works,
temporary directories included. To have the same in the VM, mount them instead of `~/workspace` alone:

```
limactl start --name=mkit --mount-only /Users:w --mount-only /private:w --mount-only /var/folders:w docs/lima/mkit-ubuntu.yaml
podman system connection default lima-mkit
```

That makes the whole of `/Users` visible to what runs in the VM. The tools that use `/var/run/docker.sock` keep reaching the
Podman machine (`podman-mac-helper` points it there): give them `DOCKER_HOST` as above. Once everything runs from the VM,
`podman machine stop` and `podman machine rm` remove the old one, with its images and volumes.

## Logs

`mkitd` and HAProxy log to the output of the container (`podman logs -f mkitd`, or `docker logs`), and daemontools also keeps
them in files, in the volume `mkit-logs`: `/var/log/mkit/mkitd/current` and `/var/log/mkit/haproxy/current`, each line with a
timestamp (`@4000...`, readable with `tai64nlocal`), 20 files of 100 kB per service, the oldest removed. The files outlive the
container: they are there after `compose down` and after a new image.

There is no syslog in the image, so HAProxy logs to its standard output: on the first start
`/etc/haproxy/haproxy.d/0000_defaults.cfg` is made from [`docker/haproxy/0000_defaults.cfg`](../docker/haproxy/0000_defaults.cfg),
the default of MKIt with `log stdout format raw local0 info err` in place of the syslog address. That gives one line per connection
(`option tcplog`) or request (`option httplog`). A volume that already has a `0000_defaults.cfg` with the defaults of MKIt
(`defaults mkit-http`) keeps it: change its `log` line, or remove the file and start the container again. One from an older image
is replaced, and kept as `0000_defaults.cfg.previous`.

The logs of the pods are not here: `mkit logs <service>` reads them from the runtime.

## Moving from a native install

The HAProxy file of a service has the path of `mkit.pem` as it was when the file was written. A service written by a native
install points at the native config dir, which the container does not have: HAProxy refuses the file. Either mount the
config dir at that same path as well, or update the service (its file is written again with `/etc/mkit/mkit.pem`).

Two MKIts on one machine need their own `mkit.name` (the interface, the interfaces of the services and the default network
of the pods are named after it), their own `my_network.ip` in another network, their own port for the API (`-b`/`-p`
options) and their own configuration, database and HAProxy directories. Stop the native one first (daemon and HAProxy) if
it keeps the default name and addresses.
