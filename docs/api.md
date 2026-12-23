[← README](../README.md) · [Documentation](README.md)

# JSON API and web dashboard

`mkitd` serves a web dashboard and a JSON API. The dashboard is made on the API, so what it shows any other client can
read.

## Web dashboard

Open `https://<server>:4567/ui/` (for example `https://localhost:4567/ui/`). It asks once for your **client key**, the
id that `mkit init` made and the server has in its [`clients`](server-configuration.md#authorization) list. The key stays
in that browser; it travels in a header, never in a URL.

| tab | |
|---|---|
| Overview | services and pods by status, cpu and memory of the server, what the runtime stores (and what could be freed), the health of the daemon loops, and the database: where it is, its size, the jobs by status, and a warning when it would not survive a reboot or a job has been processing for ten minutes |
| Services | each service with its **ID** (the one the client takes: `mkit hpa status 3`; plain text, to select and copy), its pods and their [phases](probes.md#phases). The **HPA** column of a service with an [`autoscale` block](autoscaling.md) is a switch (green and to the right when the autoscaler is on): a click turns it off or on (`mkit hpa`; turning it off keeps the pods; it says why when it cannot, e.g. `min_replicas` and `max_replicas` are the same); its tooltip has the CPU of its pods over the request, the target and the pods it wants. **Start**, **Stop**, **Restart** and **Roll out** ([rollouts](rollouts.md#mkit-rollout)); all but Start ask first. the **−** and **+** next to **Remove** (of the service) take one pod away or add one (`mkit scale`; the **−** is off at `min_replicas`; past the `max_replicas` of the service the **+** raises the max as well, until the next update; the pod that leaves is the one the server chooses, with the drain; the buttons wait until the new number shows). **Remove** of a pod (in **Pods**) replaces it without a cut (a new pod first, the old one leaves with the drain); its dialog has a box that kills it instead (`graceful=false`: no drain, no time to exit) and the service gets a new one ([restart loops and replicas](probes.md#restart-loops-and-replicas)); the status of a service with pods in a restart loop has a tooltip saying how many. **Create service** takes the YAML of [a service](service.md) (pasted, or from a file). The [tags](service.md#tags) of a service are under its name (a click searches them, and the search of the **Service** column finds a service by its name or one of its tags). The arrow of a row opens **Pods**, **Details** (the tags, to edit: a cross takes one away, the field adds the ones typed, separated by commas; then what the service asked for, to read: the requests and limits of CPU and memory, the `min_replicas` and `max_replicas`, and the volumes with `ro` when read only) and **Config**: the definition as `mkit create` takes it (**Show details** adds the status, the ip and the pods, to read only), which can be edited and updated (a [rolling update](service.md#changing-a-service), asked first), and **Remove** (the pods go, the volumes and their data stay) |
| Images, Volumes | what the runtime has and which service uses it. The arrow of a row opens its details and **Remove**; **Prune unused** removes what nothing needs, after showing what would go. A volume of a service is never removed |
| Containers | every container of the runtime and the service whose pod it is. The arrow of a row opens **Start** or **Stop**, **Remove** and the id, for any container, a pod of mkit or not (to mkit that is a crash: the pod is started or created again). **Prune orphans** removes the containers that a pod left behind |
| Networks | the networks of the runtime (`bridge`, `host` and `none` marked `system` and first) and the services that run in each. The arrow opens the containers attached, with the service of each, and **Remove** (the runtime refuses a network that has containers); **Prune unused** removes the empty ones that nothing needs |

Every list can be sorted by a column: click its header (ascending, descending, back to the order of the list). Without a click, what
mkit manages comes first in Containers, Images and Volumes (by service, then what no service owns); Networks have the system ones
first. Inside those the order is by name (images and volumes by size, then name), so the lists keep their order when the page asks
again.

The arrow of a container, an image, a volume or a network has two tabs: **Operations** (the buttons and what the page knows) and **Inspect**, the JSON the runtime says of it (`GET .../inspect`, as the runtime says it: the environment of a container is in it, so the secrets that were put there too). The page does not redraw itself while an Inspect is open.

The services that own an image, a volume, a network or a container (**Used by**, **Pod of**) are links to the service, a pod in **Pods** is a link to its container, and a `volume://` volume in **Details** to the volume: the page opens that row and marks it (`#/services/3`, `#/containers/<name>`, `#/volumes/<name>`; the back button comes back, and a search that would hide the row is cleared).

The text columns can be searched: their title is a field (it says the name of the column until something is typed, with a magnifier on
the right), and only the rows that have the text in that column stay (any case, a part of the value). Several columns filter
together. **Esc**, or the cross that takes the place of the magnifier, clears the text. These columns sort with the arrow beside the
field. Services search by name and address (ip and ports); Images by tag, id and service; Volumes by name, driver and service;
Containers by name, image, state and service; Networks by name, driver and service.

The dashboard needs no build and no external resource: plain HTML, CSS and JavaScript served by `mkitd`.

## JSON API (`/api/v1`)

What the dashboard reads, and what any other client can use. The text endpoints of the command line (`/services`,
`/mkit/...`) are another thing and do not change.

### Authentication
Every call, like the rest of the server, needs the header `X-API-KEY: <client id>`, an id of the `clients` list of
`mkit_config.yml` (the one `mkit init` makes). The server answers `https` by default. Without a valid key the answer is
`401`.

### Errors
Any answer with a status of 400 or more, on a path of `/api/v1`, is

```json
{ "error": { "code": 404, "message": "Couldn't find Service 'nope'" } }
```

### Endpoints

| endpoint | answer |
|---|---|
| `GET /api/v1/overview` | mkit (its version and the container runtime it drives, `docker` or `podman`), services, pods, host and the container runtime in one answer |
| `GET /api/v1/services` | the services; `?tag=a,b` only the ones that have all of the [tags](service.md#tags) |
| `GET /api/v1/services/:id` | one service, by id or by name |
| `GET /api/v1/services/:id/config` | the definition as the YAML of `mkit create`, in `config`; `?details=true` adds status, ip, version and pods |
| `POST /api/v1/services` | create a service from the YAML in the body (`Content-Type: text/yaml`): `201` with the service, `400` when the body is not YAML or has no `service`, `409` when it exists |
| `PUT /api/v1/services/:id` | update it from the YAML in the body, a rolling update: `202` with the service (`tags_removed` has the tags the definition left out), `400` when it is of another service |
| `PUT /api/v1/services/:id/tags` | `{"add": ["a"], "remove": ["b"]}` (any of them, a list or a text `"a,b"`): adds and removes [tags](service.md#tags) with no new version, and answers `200` with the service; `400` for a tag that is not valid or a body that is not JSON |
| `DELETE /api/v1/services/:id` | remove it (a job): `202`. Its volumes, and their data, are kept |
| `PUT /api/v1/services/:id/start` | start it: `202` with the service |
| `PUT /api/v1/services/:id/stop` | stop it: `202` |
| `PUT /api/v1/services/:id/restart` | stop and start it: `202` |
| `DELETE /api/v1/services/:id/pods/:pod_id` | remove a pod without losing requests: a new pod comes first and the old one leaves with the drain ([`mkit rm-pod`](rollouts.md#mkit-rm-pod)). `?graceful=false` kills it now (no drain, no time to exit, it does not come back) and the service gets a new pod in its place. `:pod_id` is the id or the name: `202` with the service, or `404` |
| `PUT /api/v1/services/:id/scale` | a new number of pods and/or new bounds, `{"replicas": 3}`, `{"min_replicas": 2, "max_replicas": 6}` or both (whole numbers, 1 or more; the number between the min and the max, the new ones when they come with it), with no new version ([`mkit scale`](rollouts.md#mkit-scale)): `202`, or `400` for another value |
| `GET /api/v1/services/:id/hpa` | what the [autoscaler](autoscaling.md) of the service sees and wants: `configured`, `enabled`, `current`, `desired`, `min`, `max`, `target`, `utilization` (% of the CPU requested, `null` without a reading), `last_scaled_at`, `warnings` |
| `PUT /api/v1/services/:id/hpa` | `{"enabled": true}` or `{"enabled": false}`: turns the autoscaler on or off, and answers with the same status; `400` for another body, a service without an `autoscale` block, or one whose min and max are the same |
| `PUT /api/v1/services/:id/rollout` | replace its pods by new ones, one at a time and without a cut (`mkit rollout`): `202` |
| `GET /api/v1/containers` | the containers of the runtime, running or not |
| `GET /api/v1/images` | the images of the runtime |
| `GET /api/v1/volumes` | the volumes of the runtime |
| `DELETE /api/v1/images/:id` | remove an image by id (every tag): `204`, `404`, or `409` while a container uses it |
| `DELETE /api/v1/volumes/:name` | remove a volume: `204`, `404`, or `409` while a container or a service of mkit uses it |
| `GET /api/v1/networks` | the networks of the runtime and the services that run in each (`used_by`), without their containers |
| `GET /api/v1/networks/:name` | one network, with the containers attached, their address and the service whose pod each one is (`used_by`, `null` for a container that is not a pod): `404` when there is none |
| `DELETE /api/v1/networks/:name` | remove a network: `204`, `404`, or `409` while containers are attached (and for `bridge`, `host` and `none`) |
| `POST /api/v1/networks/prune` | remove the empty networks that nothing needs (see below) |
| `GET /api/v1/containers/:name/inspect` | what the runtime says of the container, as it says it (its own JSON, the environment too: the same as `docker inspect`): `404` when there is none |
| `GET /api/v1/images/:id/inspect` | the same for an image, by id (`sha256:...`) |
| `GET /api/v1/volumes/:name/inspect` | the same for a volume |
| `GET /api/v1/networks/:name/inspect` | the same for a network (the other one, `GET /networks/:name`, is the one with its containers and the services) |
| `POST /api/v1/containers/:name/start` | start a container (any container of the runtime, a pod of mkit or not): `204`, or `404` |
| `POST /api/v1/containers/:name/stop` | stop a container: `204`, or `404` |
| `DELETE /api/v1/containers/:name` | remove a container, running or not: `204`, or `404` |
| `POST /api/v1/containers/prune` | remove the stopped containers of mkit that no pod owns (see below) |
| `POST /api/v1/images/prune` | remove the images that nothing needs (see below) |
| `POST /api/v1/volumes/prune` | remove the volumes that nothing needs (see below) |
| `GET /api/v1/host` | cpu and memory of the machine mkitd runs on |
| `GET /api/v1/health` | the loops of the daemon: `200`, or `503` when one is stuck |
| `GET /api/v1/ready` | whether the daemon can do its work: `200`, or `503` when what it needs (the container runtime) is missing, with a check per requirement |

The three operations are asynchronous (they publish a job): the `202` carries the service as it was when the request
came; read it again a moment later. A path of `/api/v1` that is not in the table answers `404`.

If the container runtime does not answer, `containers`, `images` and `volumes` answer `503`; `overview` still answers
and says so in `docker`.

#### Service
```json
{
  "id": 1, "name": "httpbin", "ip": "10.210.198.10",
  "ports": [{ "mode": "http", "port": 80, "ssl": false }],
  "status": "RUNNING", "replicas": 1, "pods_ready": 1, "pods_total": 1, "pods_in_loop": 0, "hpa": null,
  "resources": { "min_replicas": 1, "max_replicas": 1, "requests": { "cpu": "250m" }, "limits": { "memory": "256Mi" } },
  "volumes": [{ "uri": "volume://data:/data:ro", "name": "data", "path": "/data", "read_only": true }],
  "tags": ["test"], "restart_reasons": { "liveness": 1 },
  "pods": [{
    "name": "ba4ef6f1d033", "phase": "RUNNING", "ready": true, "ip": "172.17.0.4", "restarts": 0,
    "crash_count": 0, "restart_loop": false, "created_at": "2026-11-30T11:57:00Z", "started_at": "2026-11-30T11:58:00Z",
    "age_seconds": 180, "up_seconds": 120, "next_restart_at": null, "creation_error": null,
    "last_exit_code": 137, "time_to_ready_seconds": 1.5
  }]
}
```
`tags` is the list of its [tags](service.md#tags). `resources` is what the service defined (`requests` and `limits` only have the amounts it gave; the bounds are always there), `volumes` its volumes (`name` is where it comes from, `path` where it goes in the container). `phase` is `CREATING`, `STARTING`, `RUNNING`, `RESTARTING`, `STOPPED` or `FAILED`. `up_seconds` is the time since the
container last started, `null` while it is not running. `next_restart_at` is only there while the supervisor waits to
restart the pod, `replicas` is the number of pods the service wants (`pods_total` is the number it has, which differs while a pod is replaced or retired), `max_replicas` is the most pods it may keep, `restart_loop` is true after 3 crashes in a row (`crash_count`), `creation_error` when the container could not be created. `restart_reasons` is how many times its pods restarted, by [why](metrics.md#why-a-pod-restarts), `last_exit_code` the code of the last time a container ended (`null` before) and `time_to_ready_seconds` how long it took to be ready since it started (`null` while it is not). `hpa` is `null` for a service without an `autoscale` block, and for the others what `GET /api/v1/services/:id/hpa` says (`enabled`, `current`, `desired`, `min`, `max`, `target`, `utilization`, `last_scaled_at`, `warnings`).

#### Prune
The runtime only knows containers, so it takes the image or the volume of a service that is merely stopped for unused.
The prune of mkit does not: it only takes what no container and no service of mkit needs (the image of a service, the
`volume://` volumes of a service, and anything the runtime did not say the use of, stay). `?dry_run=true` only says what
would go.

```json
{ "dry_run": false, "bytes": 350,
  "items": [{ "name": "old:1", "bytes": 300 }],
  "failed": [{ "name": "other:2", "message": "the runtime's own words" }] }
```
`containers/prune` only takes the containers that mkit created (it labels them `mkit.managed=true`) that are not running
and that no pod owns, the ones left when the database was lost or a service was removed while `mkitd` was down. A pod that
is merely stopped is kept, and so is any container of somebody else, or one created before the label existed (remove those
by hand). Their size is not counted: `bytes` is `0` for them.

`networks/prune` takes the networks that have no container and are not `bridge`, `host` or `none`, and that no service of
mkit runs in (a service makes its network again when it starts, but the one it uses is not offered). A network takes no
space of its own: `bytes` is `0`.

`bytes` is the most that is freed: the layers that images share stay while another image has them. A volume of a
service is never removed (`409`), the image of a stopped service can be (the service pulls it again when it starts).

#### Controlling a container
The three calls take the **name** of the container (the `name` of `GET /containers`): it is how mkit finds its own
containers (the name of a pod, unique and known before the container exists). They do not look at who owns the container.
For the container of a pod that is the same as a crash: the supervisor starts a stopped pod again, and a removed container
is created again, with the backoff of the restarts. To stop a service for good, stop the service.

#### Containers, images, volumes, networks
Each one has `used_by`: which service of mkit owns it (`null` or `[]` when none does). The owner comes from the models
(the image of the service, its `volume://` volumes, the names of its pods). The only label is `mkit.managed=true` on the containers mkit creates, which the prune of containers goes by.

```json
{ "id": "...", "name": "httpbin-1", "image": "kennethreitz/httpbin", "state": "running", "status": "Up 2 hours",
  "created_at": "2026-11-30T10:00:00Z",
  "used_by": { "service_id": 1, "service_name": "httpbin", "pod": "httpbin-1" } }

{ "id": "sha256:...", "tags": ["alpine:3.20"], "bytes": 12182311, "shared_bytes": null, "containers": 1,
  "created_at": "2026-04-17T00:00:00Z", "used_by": [{ "service_id": 2, "service_name": "web" }] }

{ "name": "data", "driver": "local", "mountpoint": "/var/lib/docker/volumes/data/_data", "bytes": 0, "ref_count": 1,
  "created_at": "2026-11-30T10:00:00Z", "used_by": [{ "service_id": 3, "service_name": "db" }] }
```
A size or a count that the runtime does not know is `null`.

A network has `predefined` (`bridge`, `host`, `none`: the runtime makes them and does not remove them) and its `used_by`
is the services that run in it. The list does not say its containers (the runtime only says them for one network at a
time): `GET /networks/:name` does, with the address of each and the service whose pod it is.

```json
{ "id": "...", "name": "mkit", "driver": "bridge", "scope": "local", "internal": false,
  "subnets": [{ "subnet": "172.19.0.0/16", "gateway": "172.19.0.1" }], "created_at": "2026-11-29T09:31:00Z",
  "predefined": false, "used_by": [{ "service_id": 1, "service_name": "web" }],
  "containers": [{ "name": "web-1", "ip": "172.19.0.2", "used_by": { "service_id": 1, "service_name": "web", "pod": "web-1" } }] }
```
(`containers` only in `GET /networks/:name`.) The lists of containers and networks are sorted by name, the networks of the
runtime first.

#### Overview
```json
{
  "mkit": { "version": "0.33.0", "started_at": "...", "uptime_seconds": 9005,
            "health": { "healthy": true, "loops": [{ "name": "watchdog", "healthy": true, "last_tick_at": "...", "last_error": null }] },
            "readiness": { "ready": true, "waiting": 0, "checks": [{ "name": "runtime", "ok": true, "since": "...", "error": null }] } },
  "services": { "total": 3, "by_status": { "RUNNING": 2, "STOPPED": 1 } },
  "pods": { "total": 6, "by_phase": { "RUNNING": 5, "RESTARTING": 1 } },
  "host": { "cpus": 4, "load": [1.2, 0.9, 0.6], "memory": { "total": 8589934592, "available": 5000000000, "used": 3589934592 } },
  "database": { "adapter": "sqlite3", "path": "/var/lib/mkit/development.sqlite", "bytes": 106496, "wal_bytes": 4120032,
                "journal_mode": "wal", "volatile": false, "jobs": { "READY": 0, "PROCESSING": 1 },
                "oldest_processing_seconds": 4 },
  "docker": {
    "available": true, "name": "host", "version": "29.8.0", "api_version": "1.56", "os": "Ubuntu 22.04", "kernel": "5.15",
    "driver": "overlay2", "root_dir": "/var/lib/docker", "cpus": 4, "memory": 8589934592,
    "containers_total": 11, "containers_running": 4, "images": 11,
    "usage": { "images": { "total": 11, "active": 5, "bytes": 4482412810, "reclaimable": 2949000000 },
               "containers": {}, "volumes": {}, "build_cache": {} }
  }
}
```
- While the daemon is not ready (the container runtime is away, or its pods were not yet brought in line with it) what it
  has of the services and pods may be stale, so their status and phase are `UNKNOWN` (here, in `/services` and in `mkit ps`)
  and no pod is ready. `mkit.readiness.waiting` is how many requests wait in the queue; the dashboard says it in a banner.
- `host.load` and `host.memory` are `null` when the machine has no `/proc` (not Linux).
- `database` is where the daemon keeps its state. `volatile` is `true` for a file that does not survive a reboot (in
  `/tmp`, `/var/tmp`, `/dev/shm`, `/run`, or `:memory:`): every service, pod and address goes with it, and the dashboard
  says so. `jobs` is a count by status, `oldest_processing_seconds` how long the oldest job has been
  processing (a job that stays there holds its service). What could not be read, for instance while the database is
  locked, is `null`. `path`, `bytes`, `wal_bytes` and `journal_mode` are only for an SQLite database.
- `docker.usage` is what the daemon says it stores, by kind: how many objects (`total`), how many are in use (`active`),
  their `bytes` and the bytes that could be freed (`reclaimable`). The runtime does not report the capacity or the free
  space of the disk, so there is no percentage of the disk. The daemon works these numbers out when asked and it can
  take seconds, so `overview` reads them from a cache of 30 seconds. So it does the version, the operating system, the
  kernel, the driver and the memory the runtime says of itself (Podman takes about a second to say them); the counts of
  containers and images are read from their lists on every call.
- When the runtime does not answer, `docker` is `{ "available": false, "error": "..." }` and the rest is as usual.

## See also

[Command line](client.md#command-line) · [Server configuration](server-configuration.md) · [Rollouts](rollouts.md)
