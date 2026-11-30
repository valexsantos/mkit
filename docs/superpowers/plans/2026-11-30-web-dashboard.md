# Web dashboard and JSON API Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a read-only JSON API under `/api/v1` (plus start / stop / restart of services) and a static dashboard on top of it.

**Architecture:** the Docker contract (`MKIt::Container`) grows with listings and system numbers; plain Ruby objects (`Host`, `UsedBy`, `Overview`, presenters) build the data; one Sinatra controller serves it as JSON behind the existing `X-API-KEY` filter; a Rack middleware serves the static page before the filter.

**Tech Stack:** Ruby 3.2, Sinatra 3.2.0, Minitest + Mocha, rack-test, plain HTML/CSS/JS modules (no build).

**Spec:** `docs/superpowers/specs/2026-11-30-web-dashboard-design.md`

## Global Constraints
- No Node toolchain, no build step, no CDN or external font: the page works offline on a LAN.
- Authentication stays as it is: `X-API-KEY` in `clients` of `mkit_config.yml`. The static page needs no key, `/api/v1` always does.
- No disk capacity or percentage of the disk anywhere: only what `GET /system/df` reports (count, in use, size, reclaimable).
- No removal of images or volumes, no exec, no logs in the browser.
- Start / stop / restart answer `202` (the jobs are asynchronous).
- Errors of `/api/v1` are `{"error":{"code":<int>,"message":"..."}}`.
- Real Docker payloads come from `make capture-fixtures` (Docker 29.10.1 dind); unit specs read them, they are not hand written.
- Gem files come from `git ls-files`: every frontend file is tracked.

## Review Focus
- Docker is down or `Container::Error` on a listing: `/api/v1/overview` still answers, with `docker: {available: false, error: ...}`, and `/images` etc. answer `503`.
- Empty database (no services, a service without pods): counts are `0`, lists `[]`, `ready_total` `0/0`.
- Unknown service id or name: `404` in JSON; a service addressed by name works like by id.
- Missing or wrong key: `401` in JSON on `/api/v1`, and `200` for `/ui/` and its files.
- A path outside the page root (`/ui/../config/mkit_config.yml`, `%2e%2e`) never serves a file.
- An image / volume / container used by two services lists both in `used_by`; an image `nginx` matches a service with `nginx:latest`.

---

### Task 1: Contract, value objects and Docker implementation (listings, system)

**Files:**
- Create: `lib/mkit/container/images.rb`, `lib/mkit/container/system.rb`, `lib/mkit/container/models.rb` (value objects), `lib/mkit/container/docker/images.rb`, `lib/mkit/container/docker/system.rb`
- Modify: `lib/mkit/container/containers.rb` (+`list`), `lib/mkit/container/volumes.rb` (+`list`), `lib/mkit/container/api.rb` (+`images:`, `system:`), `lib/mkit/container/docker/{containers,volumes,mapper,api}.rb`, `spec/container/contracts_spec.rb`
- Test: `spec/container/docker/{mapper,images,system,containers,volumes}_spec.rb`

**Interfaces:**
- Produces (value objects, `Struct` with `keyword_init`, in `MKIt::Container`):
  `ContainerSummary(id, name, image, state, status, created_at)`, `Image(id, tags, size, shared_size, containers, created_at)`, `VolumeInfo(name, driver, mountpoint, size, ref_count, created_at)`, `SystemInfo(name, version, api_version, os, kernel, driver, root_dir, cpus, memory, containers_total, containers_running, images)`, `DiskUsage(images, containers, volumes, build_cache)` where each is `UsageCategory(count, active, size, reclaimable)`.
- Produces (contract): `Containers#list -> [ContainerSummary]` (all, running or not), `Volumes#list -> [VolumeInfo]` (size / ref_count nil when the runtime does not say), `Images#list -> [Image]`, `Images#find(id) -> Image|nil`, `System#info -> SystemInfo`, `System#usage -> DiskUsage`. `Container::Api` exposes `images` and `system`.
- Consumes: the Docker endpoints `GET /containers/json?all=1`, `GET /volumes` and `GET /system/df?type=volume`, `GET /images/json`, `GET /info`, `GET /system/df`.

- [ ] **Step 1:** extend `scripts`: add the scenario `listings` to `integration/capture_fixtures.rb` (one container, one volume, the images present) recording `containers_list`, `images_list`, `volumes_list`, `info` and `system_df` as `spec/fixtures/docker/api-<v>/*.json` (normalize hostname `Name`, `ID`, `SystemTime`, timestamps already handled). Run `make capture-fixtures` on the VM, copy the files back.
- [ ] **Step 2:** failing mapper specs over those fixtures: one test per value object (`Mapper.container_summary`, `.image`, `.volume_info`, `.system_info`, `.disk_usage`) asserting the real values (counts, sizes, tags, `driver == 'overlay2'`, reclaimable <= size).
- [ ] **Step 3:** implement the mapper functions; failing then passing specs for `Docker::Images`, `Docker::System`, `Containers#list`, `Volumes#list` with a stubbed client returning the fixtures (request path asserted, e.g. `'/system/df'`, `type: 'volume'`).
- [ ] **Step 4:** contract: `CONTRACTS` / `IMPLEMENTATIONS` in `contracts_spec.rb` gain `Images`, `System` and the new methods (abstract raises `NotImplementedError`, docker implements). `Docker::Api.build` wires `images:` and `system:`.
- [ ] **Step 5:** integration spec `integration/container/listings_spec.rb` against the dind: a container, an image and a volume created by the test are in the listings; `usage` has `images.count >= 1`; `info.driver` is not empty.
- [ ] **Step 6:** `make test`, then `make integration` on the VM; commit `feat: the container contract lists containers, images and volumes and reports the usage`.

### Task 2: Host numbers

**Files:** Create `lib/mkit/host.rb`; Test `spec/host_spec.rb` with samples in `spec/fixtures/proc/{loadavg,meminfo}` (copied from the VM).

**Interfaces:**
- Produces: `MKIt::Host.new(proc_dir: '/proc', cpus: Etc.nprocessors)`; `#snapshot -> { 'cpus' => Integer, 'load' => [Float, Float, Float] | nil, 'memory' => { 'total' => bytes, 'available' => bytes, 'used' => bytes } | nil }`; pure parsers `Host.parse_loadavg(text)`, `Host.parse_meminfo(text)` (kB -> bytes).

- [ ] **Step 1:** failing specs: parse the real `loadavg` (`[0.12, 0.34, 0.56]`) and `meminfo` (`total`, `available`, `used = total - available`); `snapshot` over a dir with the samples; a dir without the files gives `load: nil, memory: nil` (macOS / unreadable), never raises.
- [ ] **Step 2:** implement; **Step 3:** run; **Step 4:** commit `feat: host cpu and memory`.

### Task 3: TtlCache, UsedBy, presenters, Health#to_h

**Files:** Create `lib/mkit/ttl_cache.rb`, `lib/mkit/app/helpers/used_by.rb`, `lib/mkit/app/helpers/api_presenters.rb`; Modify `lib/mkit/health.rb` (+`#to_h`); Test `spec/ttl_cache_spec.rb`, `spec/app/used_by_spec.rb`, `spec/app/api_presenters_spec.rb`, `spec/health_spec.rb`.

**Interfaces:**
- `MKIt::TtlCache.new(ttl:, clock: -> { Time.now })`; `#fetch(key) { value }` computes once per `ttl` seconds, thread safe, does not cache a raise.
- `MKIt::UsedBy.new(services)`; `#image(tags) -> [{'service_id','service_name'}]` (a tag without `:` means `:latest`), `#volume(name)` (services with a `docker` ctype volume of that name), `#container(name) -> {'service_id','service_name','pod'} | nil` (the pod of that name).
- `MKIt::ApiPresenters`: module functions `service(srv, now:) -> Hash` (`id`, `name`, `ip`, `ports: [{mode, port, ssl}]`, `status`, `pods_ready`, `pods_total`, `pods: [pod]`), `pod(pod, now:) -> Hash` (`name`, `phase`, `ready`, `ip`, `restarts`, `created_at`, `started_at`, `age_seconds`, `up_seconds` (nil unless live), `next_restart_at`, `creation_error`), `container/image/volume(obj, used_by)`, `docker_usage(DiskUsage)`.
- `Health#to_h -> { 'healthy' => bool, 'loops' => [{'name','healthy','last_tick_at','last_error'}] }`.

- [ ] **Step 1:** failing specs with stand-in structs (same style as `service_list_spec`): `service` for a service with 3 pods (1 ready) gives `pods_ready 1, pods_total 3`; a service without pods `0/0`; `up_seconds` nil for a pod that is not live; `used_by` two services for one image, `nginx` vs `nginx:latest`; cache computes once inside the ttl, again after it, and does not store a failure; `Health#to_h` shape.
- [ ] **Step 2:** implement; **Step 3:** `make test`; **Step 4:** commit `feat: presenters, ownership and a ttl cache for the api`.

### Task 4: The read API

**Files:** Create `lib/mkit/app/controllers/api_controller.rb`, `lib/mkit/app/helpers/overview.rb`; Modify `lib/mkit.rb` (require), `bin/mkitd` (`use ApiController`); Test `spec/app/api_controller_spec.rb` (rack-test), `spec/app/overview_spec.rb`.

**Interfaces:**
- Consumes: Tasks 1-3; `Service.all`, `Service.find_by_id|find_by_name`, `Container::Registry.api`, `MKIt::Health.of(MKIt::System)`.
- Produces: `ApiController < MKIt::Server` with `GET /api/v1/{overview,services,services/:id,containers,images,volumes,host,health}`; JSON errors (`error 400..599` handler builds `{"error":{...}}` from the status and the halted message); `MKIt::Overview.new(started_at:, services:, host:, containers:, health:, cache:)#to_h` per the spec (mkit `version`, `started_at`, `uptime_seconds`, `health`; `services.total/by_status`; `pods.total/by_phase`; `host`; `docker`: `available`, `version`, `api_version`, `driver`, `containers`, `images`, `usage` with the 4 categories, cached 60 s).

- [ ] **Step 1:** failing controller specs (Rack::Test over `ApiController`, config file stubbed with a client id, `Service` stand-in stubs, a fake containers api): 401 with the JSON error without the key; `200` list for `services`; `404` JSON for an unknown id and `200` by name; `containers/images/volumes` carry `used_by`; `503` JSON when the runtime raises `Container::Error`, while `overview` still `200` with `docker.available == false`; `health` `503` when a loop is stuck.
- [ ] **Step 2:** implement the controller and `Overview`; **Step 3:** run; **Step 4:** commit `feat: read only json api (/api/v1)`.

### Task 5: Service operations

**Files:** Modify `lib/mkit/app/controllers/api_controller.rb`; Test `spec/app/api_controller_spec.rb`.

**Interfaces:** `PUT /api/v1/services/:id/{start,stop,restart}` -> `202` + the service JSON; publishes `MkitJob` with the same topics as `ServicesController` (`:start_service`, `:stop_service`; restart = stop then start).

- [ ] **Step 1:** failing specs: each verb publishes the expected job(s) (`MkitJob.expects(:publish)` with the topic and `service_id`), answers `202`; unknown service `404` and no job; `GET` on these paths is not routed (`404`/`405`).
- [ ] **Step 2:** implement; **Step 3:** run; **Step 4:** commit `feat: start, stop and restart a service through the api`.

### Task 6: Static page delivery

**Files:** Create `lib/mkit/ui_middleware.rb`; Modify `lib/mkit.rb`, `bin/mkitd` (`use MKIt::UiMiddleware` **before** the controllers); Test `spec/app/ui_middleware_spec.rb`.

**Interfaces:** `MKIt::UiMiddleware.new(app, root: <gem>/lib/mkit/app/public)`; serves `/ui` (redirect to `/ui/`), `/ui/` (`index.html`) and `/ui/<file>` through `Rack::Files`, headers `Content-Security-Policy: default-src 'self'`, `Cache-Control: no-cache`; any other path goes to `app`.

- [ ] **Step 1:** failing specs: `/ui/` `200` HTML with the CSP header and **no key**; `/ui/app.css` `200` with `text/css`; `/ui/../mkit_config.yml` and `/ui/%2e%2e/x` not `200`; `/api/v1/overview` still goes to the app (a fake app asserts it was called).
- [ ] **Step 2:** implement with a placeholder `index.html`; **Step 3:** run; **Step 4:** commit `feat: serve the dashboard files without the key`.

### Task 7: The dashboard

**Files:** Create `lib/mkit/app/public/ui/{index.html,app.css,app.js}` and `lib/mkit/app/public/ui/js/{api,state,format}.js`, `lib/mkit/app/public/ui/js/views/{overview,services,images,volumes,containers}.js`.

**Interfaces:** consumes only `/api/v1`. `api.js` exports `request(path, {method})` (adds `X-API-KEY` from `localStorage`, throws on non-2xx with the JSON error, a `401` clears the key and shows the key prompt); `format.js` exports `bytes(n)`, `duration(s)`, `ago(iso)`; each view exports `render(root, data)`.

- [ ] **Step 1:** the page: key prompt on the first visit, then a header (mkit version, health badge, refresh state) and tabs (Overview, Services, Images, Volumes, Containers). Overview cards: host cpu (load vs cpus) and memory with a sparkline per metric kept in the page; Docker usage by category (count, in use, size, reclaimable); counts of services by status and pods by phase. Services: table with ip, ports, ready/total, phase badges, expandable pods, **start / stop / restart buttons, stop and restart ask for confirmation**. Images / Volumes / Containers: tables with `used_by`.
- [ ] **Step 2:** polling every 5 s while `document.visibilityState === 'visible'`; light and dark themes (`prefers-color-scheme`); readable at phone width; no external requests (the CSP must not be violated: no inline script or style).
- [ ] **Step 3:** serve the page from a Rack app with stub data and look at it in the browser (desktop and phone width, light and dark); fix what is wrong.
- [ ] **Step 4:** commit `feat: web dashboard`.

### Task 8: Documentation and verification

**Files:** Create `docs/api.md`; Modify `README.md` (a short "Web dashboard" section: URL `/ui/`, the key, what it shows), `docs/architecture.md` (the contract additions, the API and the page).

- [ ] **Step 1:** `docs/api.md`: every endpoint, a real response example from the specs, the error shape, auth.
- [ ] **Step 2:** `make test` (all green), `make integration` on the VM (all green), `rubocop` on the new files without offenses.
- [ ] **Step 3:** push `feature/web-dashboard` and `stack/web-dashboard-base`, open the PR on Gitea with base `stack/web-dashboard-base` (stacked on #32 and #33; retarget to `master` when they merge).
