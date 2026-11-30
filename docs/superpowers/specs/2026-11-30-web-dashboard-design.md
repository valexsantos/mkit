# Web dashboard and JSON API

Status: proposed (2026-11-30), waiting for approval.

## Intent
See the state of the server and of its services in a browser, with a stable JSON API under it. mkit gives every service
its own IP, so nobody manages ports on `localhost` (unlike `kubectl` or `docker compose` on a Mac); the dashboard is
where that shows: the services, their IPs, their pods and phases, and what the host and Docker are doing.

## Goals
- A JSON API under `/api/v1`: read the services, pods, containers, images, volumes, the host and the mkit health, and
  start / stop / restart a service.
- A dashboard served by `mkitd`, with no build step: overview (host cpu and memory, what Docker uses on disk, counts,
  health), services (with their pods and phases, and the start / stop / restart buttons), images, volumes, containers.
- One source of truth: the text output of `mkit ps` and the JSON read the same data.

## Non-goals (this version)
- Managing images and volumes from the web (remove, prune), browsing the files of a volume.
- A shell (exec) or logs in the browser. The websockets exist; the browser needs a way to send the key (subprotocol)
  and that is left for when they are wanted.
- Users, roles, or any change of the authentication model.
- Replacing the text endpoints: the CLI keeps using them.

## Anti-goals
- A Node toolchain, a build step, or a CDN in the project: the dashboard must work on a LAN without internet.
- Two ways to compute the same status (one for text, one for JSON).

## Constraints
- Sinatra 3.2.0, one `MKIt::Server` base class with the `X-API-KEY` filter (`clients` of `mkit_config.yml`), https by
  default. The CLI client sends the key in the header.
- The gem is built from `git ls-files` and published by `.github/workflows/publish.yml` when a tag is pushed: the
  frontend files must be tracked in git to travel in the gem.
- The server is Linux: the host cpu and memory can be read from `/proc`. The disk of the host is not shown: what
  matters is what Docker stores, and Docker reports it.
- Start / stop are asynchronous (`MkitJob`): the API answers `202`, not the final state.

## Approaches considered
- **A. Static pages, no build (chosen).** HTML, CSS and JS modules in the repository, `fetch` with the key in the header.
  Fits the authentication as it is, no toolchain, small to keep. Cost: the components are written by hand.
- B. Pages rendered by the server (ERB). A browser navigation does not send `X-API-KEY`, so it needs a cookie session:
  reopens the authentication.
- C. A SPA with a build (React / Vite). The best components, but a Node toolchain and a build step in a Ruby gem.
  Can replace A later without touching the API.

## Design

### 1. The Docker contract grows (`MKIt::Container`)
Listing and inspecting, no removal. Abstract in the contract, implemented in `Container::Docker`, so a Podman can come
later:
- `Containers#list`, `Volumes#list`, new `Images` (`list`, `find`), new `System` (`info`: version, cpus, memory, root
  dir; `usage`: bytes used by images, containers, volumes, build cache).
- Runtime neutral value objects like the existing `Info` (`Image`, `VolumeInfo`, `SystemInfo`, `DiskUsage`), built by the
  `Mapper` from the Docker payloads.
- Real fixtures recorded with `make capture-fixtures` for each new payload and integration tests against the `dind`.

### 2. The host (`MKIt::Host`)
cpu count and load average (`/proc/loadavg`) and memory (`/proc/meminfo`). No disk: the free space of the host is not
shown. Parsers are pure functions over the text, so they are tested with real samples.

### 2b. What Docker stores
The numbers come from the daemon (`GET /system/df`), not from the filesystem, so they work whatever the storage driver
or the install is (a snap Docker keeps its data in `/var/snap/docker/...`) and when the daemon is not on the same machine:
images, containers, local volumes and build cache, each with its count, how many are in use, the size and the
reclaimable size. Docker does not report the capacity or the free space of the disk (the `overlay2` driver gives
none), so there is no percentage of the disk: the dashboard shows what Docker uses and what it could free. The daemon computes the sizes when asked and can take seconds with many volumes, so `/overview` reads
them from a cache of about 60 s and never on every poll.

### 3. The API (`/api/v1`, JSON, same filter and base class)
| endpoint | what |
|---|---|
| `GET /overview` | mkit (version, uptime), health, counts (services by status, pods by phase), host, Docker summary |
| `GET /services`, `GET /services/:id` | service with ip, ports, status, ready/total and its pods (phase, ready, restarts, ip, age, up, next_restart_at, creation_error) |
| `PUT /services/:id/start`, `/stop`, `/restart` | `202` with the service |
| `GET /containers`, `/images`, `/volumes` | what Docker has, each with `used_by` (the service / pod of mkit that owns it, or null) |
| `GET /host`, `GET /health` | host numbers; the daemon loops (`200` / `503` like `/mkit/health`) |

- Errors are `{"error": {"code": 404, "message": "..."}}`.
- `used_by` comes from the models (`Service#image`, `Volume`, the names of the pods): no labels are needed in Docker.
- A presenter per resource builds the data once; `ServiceList` (text) and the JSON both use it.
- Documented in `docs/api.md`.

### 4. The dashboard (`lib/mkit/app/public/ui/`, served at `/ui/`)
- Sinatra serves the files of the public folder before the `before` filters run, so the page loads without a key and
  every `/api/v1` call needs it. **To verify in the first PR with a spec** (static file `200` without the key, API `401`).
- On the first visit it asks for the key (the one `mkit init` made), keeps it in `localStorage` and sends it in the
  `X-API-KEY` header. Not a cookie, so it is not exposed to CSRF.
- `Content-Security-Policy: default-src 'self'`: no external script can read the key.
- Polling every 5 s while the tab is visible. Host history for the sparklines is kept in the page (no server storage).
- Light and dark themes, readable on a phone, no external fonts or libraries.
- The buttons stop and restart ask for confirmation.

### 5. One pull request (the merge is the user's)
It is big, so it is built and committed in layers, in this order, and the description says to read it that way:
1. The Docker contract (list / inspect, `info`, `usage`) with fixtures and integration tests.
2. `MKIt::Host` and the read API (`/api/v1`), with `docs/api.md`.
3. The start / stop / restart operations in the API.
4. The dashboard.

## Left to the builder
The visual design (spacing, colours, charts), the exact field names inside each resource (the table above fixes the
resources), the polling interval, and how many samples of history the sparklines keep.
