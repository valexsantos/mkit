[← Documentation](README.md)

# Running MKIt in a container

The repository has a `Dockerfile`: one image with `mkitd` and HAProxy, kept running by [daemontools](https://cr.yp.to/daemontools.html)
(`svscan` is the main process; there is no systemd). If `mkitd` or HAProxy dies, it is started again.

```
podman build -t mkit .
podman run -d --name mkitd --network host \
  --cap-add NET_ADMIN --device /dev/net/tun \
  -v /run/podman/podman.sock:/run/podman/podman.sock \
  -v mkit-etc:/etc/mkit -v mkit-data:/var/lib/mkit -v mkit-haproxy:/etc/haproxy/haproxy.d \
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

The three volumes hold the configuration and the certificate (`/etc/mkit`), the database (`/var/lib/mkit`) and the
HAProxy configurations of the services (`/etc/haproxy/haproxy.d`).

## On a Mac: a VM with Lima

MKIt needs Linux and a rootful runtime, which a Mac does not have. A small VM does, and [Lima](https://lima-vm.io) makes one. It
works like a Podman machine, but the VM gets an address the Mac can reach and mounts the directories you choose.

```
brew install lima
limactl start --name=mkit --vm-type=vz --network=vzNAT --cpus=2 --memory=4 --disk=20 \
  --mount-only ~/workspace:w template:podman-rootful
```

This makes a VM with rootful Podman (its socket is `/run/podman/podman.sock`), `~/workspace` mounted writable at the same path
as on the Mac, and `vzNAT`, which gives the VM an address that the Mac reaches (`limactl shell mkit ip -4 -br addr show lima0`).
`limactl stop mkit` stops it, `limactl delete mkit` removes it.

The client runs on the Mac. Make its id first (see [client configuration](client.md#configuration)), and give it to the server:

```
mkit init      # prints the id of your client
```

Run the image from a checkout of the repository, which the VM sees at the same path. `limactl shell` does not pass your
environment to the VM, so give the variable inside it, and the full path of your checkout (`sudo` runs as root):

```
limactl shell mkit sudo dnf install -y podman-compose
limactl shell mkit sudo env MKIT_CLIENTS=<the id of your client> sh -c \
  'cd /Users/you/workspace/mkit && podman compose -f docker/compose.yml up -d --build'
```

Then set the address of the VM (`lima0` above) as the server of a profile in `~/.mkit/mkitc_config.yml`
(`server.uri: https://<address>:4567`) and use `mkit` as usual.

Without the image, `limactl shell mkit` opens a shell in the VM, where you install the gem as on any Linux (see
[Install](../README.md#install)); Podman and its socket are already there.

To use the `podman` of the Mac against that VM (`podman --connection lima-mkit ps`):

```
podman system connection add lima-mkit unix://$HOME/.lima/mkit/sock/podman.sock
```

The services get their addresses on the VM (`10.210.198.0/24` by default), not on the Mac.

## Moving from a native install

The HAProxy file of a service has the path of `mkit.pem` as it was when the file was written. A service written by a native
install points at the native config dir, which the container does not have: HAProxy refuses the file. Either mount the
config dir at that same path as well, or update the service (its file is written again with `/etc/mkit/mkit.pem`).

Two MKIts on one machine need their own `mkit.name` (the interface, the interfaces of the services and the default network
of the pods are named after it), their own `my_network.ip` in another network, their own port for the API (`-b`/`-p`
options) and their own configuration, database and HAProxy directories. Stop the native one first (daemon and HAProxy) if
it keeps the default name and addresses.
