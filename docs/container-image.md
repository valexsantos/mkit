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
  mkit
```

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

The first start copies `docker/mkit_config.yml` to `/etc/mkit` when there is no `mkit_config.yml` there. It differs from
`config/mkit_config.yml` in `haproxy.ctrl`, which drives HAProxy through daemontools (`svc`, `svstat`, and `kill -USR2` for
the reload) instead of `systemctl`. Put your `clients` ids in it. To use an existing configuration, keep that `ctrl` block.

The three volumes hold the configuration and the certificate (`/etc/mkit`), the database (`/var/lib/mkit`) and the
HAProxy configurations of the services (`/etc/haproxy/haproxy.d`).

## Moving from a native install

The HAProxy file of a service has the path of `mkit.pem` as it was when the file was written. A service written by a native
install points at the native config dir, which the container does not have: HAProxy refuses the file. Either mount the
config dir at that same path as well, or update the service (its file is written again with `/etc/mkit/mkit.pem`).

Two MKIts on one machine need their own `mkit.name` (the interface, the interfaces of the services and the default network
of the pods are named after it), their own `my_network.ip` in another network, their own port for the API (`-b`/`-p`
options) and their own configuration, database and HAProxy directories. Stop the native one first (daemon and HAProxy) if
it keeps the default name and addresses.
