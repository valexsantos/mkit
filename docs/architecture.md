[← README](../README.md) · [Documentation](README.md)

# Architecture

How MKIt works inside, for those who change the code. To **use** it, the other pages are the place: [rollouts](rollouts.md),
[probes and the supervisor](probes.md), [configuration](server-configuration.md), [command line](client.md#command-line).

MKIt is a Sinatra REST API (`mkitd`) that deploys containers as services/pods, with HAProxy as ingress, an internal
DNS and a SQLite database (ActiveRecord). `mkit` is the command line client of that API.

## Processes and entry points

* `bin/mkitd`: the server. Mounts `ApiController` (`/api/v1`), `ServicesController`, `MkitJobsController`, `MkitController` and
  `VaultController` as Rack middleware around `Sinatra::Application`, behind `UiMiddleware` (the dashboard).
* `bin/mkit`: the client, in `lib/mkit/client/*` (HTTP, unix socket and websocket clients). Commands are declared in
  `lib/mkit/client/commands.yaml`.

## Startup

`MKIt.startup` (`lib/mkit.rb`):

1. `configure`: config dir, SSL, default config copy, self-signed certificate, HAProxy dir; the container runtime is
   configured here (`Container::Registry.configure_from`).
2. DB connection and migrations, default configs.
3. Brings up the host interface (`MKIt::Interface`).
4. Registers the singletons in a `Dry::Container` (`MKIt::System`: `job_manager`, `mkit_dns`, `container_listener`),
   then the workers and sagas.
5. Starts the job manager and the container event listener, then `restore_operation` (recreates the service
   networks, recomputes the services status, removes the HAProxy configs of services that are not in the database and restarts
   HAProxy: a config of a service that is gone binds an address that nobody brings up, and HAProxy would not start).

### The loops

What keeps the daemon working by itself is a set of loops, each one a `MKIt::Ticker` (a thread that runs a block every `interval`
seconds and does not die when a tick raises; the health page of the dashboard says which one is stuck). They are registered in
`MKIt.startup` (`MKIt::System`) and, but the first, they wait for `RuntimeHealth#reconciled?`, so nothing acts on pods the daemon
does not know:

| | |
|---|---|
| `runtime_health` | pings the runtime, and counts the epochs: what it knows of the pods is stale when the runtime has been away |
| `container_listener` | the events of the runtime: a pod's state follows them |
| `watchdog` (`Watchdog::Monitor`) | the probes of the pods: startup, liveness, readiness |
| `supervisor` (`Watchdog::Supervisor`) | restarts the pods that died (with a backoff), brings back what is missing, retires what is left over |
| `workflow_timer`, `workflow_janitor`, `job_janitor` | expired waits and due retries of the workflows, and the removal of what is old |
| `collector` | reads the CPU and the memory of the live pods, into memory |
| `autoscaler` | from what the collector read, asks for a number of pods (see below) |

## Async job pipeline

API controllers and the container event listener enqueue `MkitJob` rows (DB backed) with a `topic`. `JobManager`
hands each job to every worker registered for its topic (`do_the(job)`).

* **Order.** The jobs of a service run **one at a time and in the order they were published**; the jobs of different
  services run together, up to `mkit.jobs.threads` (4 by default). `MkitJob.claim` is what guarantees it: one
  conditional update takes the oldest `READY` job of a service and only if none of that service is `PROCESSING`; the
  jobs with no service are one more line of their own. So every job that belongs to a service carries its
  `service_id` (also `workflow_run`, `workflow_signal`, `create_pod_saga` and `destroy_proxy_config`). A job that
  failed (`FAILED`) does not hold the service.
* **Threads.** Each one is a `Ticker` (it does not die, and shows in `mkit health` as `job_manager_1`...). It looks at
  the queue every `mkit.jobs.interval` seconds (10), and above all **when a job is published**: `MkitJob` tells the
  manager in its `after_commit` (`MkitJob.on_published`), which wakes the tickers (`Ticker#wake`), so a job does not
  wait for the interval. The interval only covers what nothing woke it for. A ticker runs jobs until none can run.
* **Restart.** The jobs that were `PROCESSING` when the daemon died go back to `READY` (`recover_interrupted`), counting
  the attempt in `retries`; one that came back more than 3 times is given up (`FAILED`), it may be what kills the daemon.
* **A busy database.** SQLite lets one writer in at a time and the threads write all the time. A connection without a
  timeout fails at once with "database is locked", so `MKIt::Database.connection_config` gives the SQLite connection a
  `timeout` of 5000 ms (what `database.yml` says wins), and the outcome of a job (done, failed) is written again if it
  still fails (`JobManager#settle`): a job left `PROCESSING` holds its service, nothing else of it runs.
* **A job whose pod is gone** (a rollout that was cancelled, a pod that was destroyed) has nothing to do: it is not a
  failure.
* **Shared things.** The jobs of different services share the one HAProxy, the Docker networks and the address pool:
  reloads and restarts of HAProxy run one at a time (`HAProxy::CONTROL`), creating a network that exists is not an error
  (`Networks#create`), and creating a service is one at a time (`Pool.reserving`, which also covers the name), so two
  services created together do not take the same address.

* Workers (`lib/mkit/workers/`, subclasses of `AWorker`) and sagas (`lib/mkit/sagas/`, subclasses of `ASaga`, e.g.
  create/destroy pod) declare their topics in `topics` and register themselves in `initialize`.
* New ones are added in `WorkerManager` / `SagaManager.register_workers`.

## Workflows

`MKIt::Workflow::Engine` (`lib/mkit/workflow/`) runs durable, compensable workflows; the sagas are now just the entry
points of their jobs. A definition (`Definition` subclass, e.g. `CreatePodWorkflow`) is a named list of steps, each
with an optional compensation:

* the state is the `WorkflowRun` record (status, `step_index`, context as json, what it waits for), saved after every
  step, so an execution survives a restart (`resume_all` queues the unfinished ones at startup);
* a step that raises fails the workflow: the steps already done are compensated, newest first (`COMPENSATED`; a
  compensation that fails too ends it `FAILED`). Steps and compensations must be idempotent;
* a step may declare `retries:` (default 0) and `backoff:` (seconds, default 5, doubled on each attempt):
  when it raises, the workflow parks in `RETRYING` (`attempts` counts them, `wait_until` is the next try) instead of
  being compensated; `Workflow::Timer` queues the due retries (`retry_due`) and the compensation only starts when
  they are used up. Migration 014 adds `attempts`;
* a step may return `wait_for(event, key, timeout:)`: the workflow parks (`WAITING`) without holding a thread until
  `Engine#signal(event, key)` (a `workflow_signal` job) resumes it with the next step. `Workflow::Timer` flags the
  ones that waited too long (`expire`) and a `workflow_run` job compensates them, the parked step included;
* a step may return `pause(seconds)`: the workflow parks (`WAITING`, `waiting_for` = `pause`) and `Engine#wake_due`
  (called by the timer) resumes it with the next step when the time is over. It is not a failure: nothing is
  compensated. The resolution is `mkit.workflow.timer_interval` (5 s by default: a pause of 5 s ends 5 to 10 s later,
  set it to 1 for a finer one);
* everything that executes steps runs in the job thread (`WorkflowWorker`: `workflow_run`, `workflow_signal`); the
  timer only flags. `PodWorker` signals `pod_ready` (key: pod id) when a pod becomes ready, which is what a rollout
  waits for.
* `Workflow::Janitor` removes the `COMPLETED` and `COMPENSATED` runs older than `mkit.workflow.retention_days` (default 7)
  once an hour; the `FAILED` ones (a compensation failed too) stay for someone to look at.

* `JobJanitor` (once a minute) puts back in the queue the jobs left `PROCESSING` that the job manager is not running
  (the outcome of the job could not be written, or its thread is gone): such a job holds its service, as nothing else of
  it runs. A job claimed in the last minute is left alone, and the attempt is counted as after a stop: one that came
  back more than 3 times is given up (`FAILED`). The jobs a stop left behind are taken up at startup.

New workflows are registered in `MKIt.startup` (`System[:workflow_engine]`).

## Models

`lib/mkit/app/model/`: `Service` (owns ports, config, resources, ingress with frontends/backends), `Pod`, `Volume`,
`Lease`/`Pool` (IP allocation in the MKIt network, `10.210.198.0/24` by default), `DnsHost`...

Every service gets a dedicated IP on a host interface. The HAProxy configuration is generated from the ERB templates in
`lib/mkit/app/templates/haproxy` into `haproxy.config_dir` (helpers in `app/helpers/haproxy.rb`).

## Container runtime

MKIt talks to the container runtime through an abstraction in `lib/mkit/container`. Docker and (rootful) Podman are
implemented; the layout is meant to make others easy to add. What each one needs and how they differ is in
[Container runtimes](container-runtimes.md).

### Configuration

```yaml
# /etc/mkit/mkit_config.yml
mkit:
  container:
    runtime: docker                  # default; or podman
    socket: /var/run/docker.sock     # default of docker (podman: /run/podman/podman.sock)
```

### Design

```
Container::Api             groups the resources below, selected by Container::Registry
 ├─ Containers             run/start/stop(timeout)/remove/find/list/exec/logs/log_path/follow_logs/attach_exec
 ├─ Networks               create/find/exists?/attach/detach/remove
 ├─ Volumes                create/find/list/remove
 ├─ Images                 list/remove
 ├─ System                 info/usage - what the runtime is and what it stores
 └─ Events                 each { |event| } - the runtime event stream

Container::Docker::*       implementation over the Docker Engine API
Container::Http::UnixClient  generic JSON/HTTP client over a unix socket
Container::Spec            runtime neutral description of a pod's container
Container::Info            what the runtime reports about a container (returned by Containers#find)
Container::Event           what the runtime reports as an event (yielded by Events#each)
```

The listings (`Containers#list`, `Images#list`, `Volumes#list`, `System`) feed the [dashboard and the API](api.md); they
return runtime neutral values too (`ContainerSummary`, `Image`, `VolumeInfo`, `SystemInfo`, `DiskUsage`).

The contracts only exchange these runtime neutral objects, never raw runtime payloads. `Docker::Mapper` turns the
Engine API payloads into `Info` and `Event` and `Docker::Payload` builds the create request from a `Spec`; a new
runtime does the same for its own API.

| `Container::Info` | |
|---|---|
| `id`, `name` | container id and name (without the leading `/` some runtimes add) |
| `running?`, `tty?` | state and whether it has a tty |
| `ip_on(network)` | ip in a network, `nil` while none is assigned |
| `exit_code`, `oom_killed?`, `error` | why the last run ended, used to explain failures in the log |

| `Container::Event` | |
|---|---|
| `kind` | what the event is about: `:container`, `:network`... |
| `action` | `:create`, `:start`, `:die`, `:destroy`, `:connect`... (without arguments) |
| `container_id`, `container_name` | the container involved, when the runtime reports it |
| `exit_code` | exit code of a `die` event |

How the events drive the pods is described in the [architecture](#pod-state-is-event-driven).

Callers never use `Docker::*` directly: models use `Container::Registry.api`, and sagas and listeners receive
the `containers` (or `api`) in their constructor, which also makes them testable without a daemon.
Errors are `Container::Error` (with the HTTP `status` when there is one), `NotFound` and `ExecFailed`.

### Adding a runtime

1. Create `lib/mkit/container/<runtime>/` with subclasses of `Container::Containers`, `Networks`, `Volumes`
   `Images`, `System` and `Events`, and a module that builds a `Container::Api` (see `docker/api.rb`). A runtime exposing a
   Docker compatible API does what `podman/` does: `Docker::Api.build` takes the `mapper:`, the `containers:` class and
   the `default_socket:` of the runtime, and `Podman::Mapper` overrides only the payloads that differ (events, image
   names, the name of the default network).
2. Map your runtime payloads to `Container::Info` and `Container::Event`, and the pod `Container::Spec` to the
   create request.
3. Register a builder in `Container::Registry::BUILDERS`.
4. Run the contract spec (`spec/container/contracts_spec.rb`) against the new classes and add specs for the
   runtime specific behavior; specs must not need a running daemon (see `spec/support/fake_daemon.rb`).

## Metrics and the autoscaler

`MKIt::Collector` (`lib/mkit/collector.rb`) reads `stats` of every live pod every `interval` seconds and keeps the last `window`
seconds in memory (nothing goes to the database; what it held is gone with the daemon). A reading that could not be made is left
out, never told as zero, and one older than three intervals is not given. `GET /metrics` (`lib/mkit/app/helpers/metrics.rb`, see
[metrics](metrics.md)) and the autoscaler only read from it: none of them goes to the runtime.

`MKIt::Autoscaler` (`lib/mkit/autoscaler.rb`) gives a service that has its autoscaler on the number of pods its CPU asks for.
`HPA::Policy` (`lib/mkit/hpa/policy.rb`) has the rules and no I/O (a number or `nil` comes out of what was measured and the time that
came in, so they are tested with a table): the recommendation is `ceil(current x use / target)`, held to the bounds and to a tolerance,
and what is done is a stabilized one (the smallest of the last window to go up, the biggest to go down, one pod at a time). The loop
does nothing while the pods are not what the service wants or a job that changes them is waiting (`Autoscaler::BUSY`), and the only
thing it writes is a `scale_service` job: that job is the only way `desired_replicas` is written, so what the supervisor settles is what
the operator or the loop asked. The settings are `mkit.collector`, `mkit.hpa` and the `autoscale` block of the service
([autoscaling](autoscaling.md)).

## Secrets: the vault

A variable of a service can be `vault://<name>/<path>#<key>`. The definition keeps the reference. `MKIt::Vault::Resolver`
(`lib/mkit/vault/`) reads the value when the container is created (`Vault::Client` over HTTP, the vaults in `mkit.vault` of the
configuration) and it lives only in the memory of that call: it is not saved in the database, a log or an error message (the message
names the variable, never the value). See [secrets in a vault](vault.md).

## Pod state is event driven

`ContainerListener` consumes the runtime events in **a single consumer thread**: a handler must never block or sleep.

* `container start`, `die`, `destroy` and `network connect` call `Pod#sync(info)`: it stores the ip
  (`sync_ip`), updates the DNS, derives `live` / `ready` (`sync_state`) and publishes `pod_ip_updated` **once**, when
  the ip or `ready` changed; the `PodWorker` then requests a new proxy config. There is no polling.
  * `live`: the container runs. `ready`: live **and** has an ip. Probes are optional and will further restrict
    `ready` (see `plans/`); without them this is the whole state. A stopped pod keeps its last ip but is not ready.
  * `start` / `die` also keep `started_at`, `restart_count` (a start after the first one) and `last_exit_code`.
  * a container that no longer exists clears the pod ip (and its DNS record, the DNS server cannot answer with an
    empty address);
  * a container that exists without an ip (stopped, not started yet) keeps the last ip: a stopped pod still counts;
  * the pod is **saved before** the job is published, the worker reads the ip from the database.
* `container die` and `oom` log why the container ended (exit code, oom, runtime error, last output lines).
  `CreatePodSaga` logs why a container could not be created or started.
* `PodReconciler` re-syncs every pod (container id, ip, state) with the runtime and publishes a single
  `update_proxy_config` per changed service. It recovers the events lost while the runtime was away. It counts the pods
  it could not read (`failures`).
* The listener works by epochs of the runtime (see `RuntimeHealth` below), not in a blind loop: each time the runtime
  comes up it asks for the events since just before it reconciles (so the ones that happen while it reads the state,
  or until the stream is up, are replayed) and reconciles until every pod was read; only then the epoch is
  `reconciled`. If the stream drops and the runtime still answers (a quick restart) a new epoch opens; if it does not,
  the probes say it is down, and its coming back opens one.
  The stream request does not retry by itself (`max_retries = 0` in `UnixClient#stream_chunks`): `Net::HTTP` repeats an
  idempotent request when the connection drops, which sent `GET /events` again with the old `since`, hid the drop from the
  listener (no epoch, no reconcile) and replayed old events. A probe of the runtime that fails for another reason (no
  thread to make, a timeout) is logged and tried again: it must not end the thread that brings the stream back.

## Watchdog (probes)

For the operator's view see [probes](probes.md).

A service may define a `startup`, a `liveness` and a `readiness` probe (`probes` section, `Probe` model): `type: http` (host to pod
`port` + `path`, 2xx/3xx passes), `type: tcp` (host to pod `port` accepts a connection: databases, caches, anything that
does not speak http) or `type: cmd` (`command` run inside the container, exit 0 passes), with `interval`,
`timeout`, `failure_threshold`, `success_threshold` and `initial_delay`. Probes are optional.

`MKIt::Watchdog::Monitor` (started in `MKIt.startup`) ticks every second over the `live` pods: it runs the probes
that are due (`HttpCheck` / `TcpCheck` / `CmdCheck`, in parallel), feeds each result to a `Tracker` (thresholds, per run of the
container) and, when a probe turns healthy / unhealthy, stores it with `Pod#apply_probe` and calls `Pod#sync`.

* startup: for applications that take long (and variably) to start. Until it passes it is the only probe that runs
  (liveness and readiness are suspended, the pod is live but not ready, phase `STARTING`); once it passes it never
  runs again in that run of the container (`startup_ok`, persisted). If it fails `failure_threshold` times in a row
  the container is halted and the supervisor starts it again: the application has `failure_threshold * interval`
  seconds to start. A rollout waits `workflow.ready_timeout` for the new pod to be ready, so keep it above that.
  The `initial_delay` of the other probes still counts from the start of the container, not from the startup passing.
* readiness: a pod is not ready after a start until its readiness probe passes (`mark_started` resets it), and it
  leaves the proxy while it fails. After a daemon restart pods keep their last readiness until probes disagree.
* liveness: when it fails the pod is no longer live and a `halt_pod` job stops the container; the supervisor (below)
  starts it again, with the same backoff as for a crash. The Monitor only observes.
* trackers live in memory; only the outcome (`startup_ok`, `liveness_ok`, `readiness_ok`, `last_probe_at`, `last_probe_error`) is
  persisted.

## How a pod leaves

For the operator's view see [rollouts](rollouts.md).

A pod that is replaced (rollout) or removed is not killed while the proxy still sends it traffic: the container died
before HAProxy knew, and the requests in progress were cut (502). `MKIt::Termination` has the two times, in seconds:

* `drain_seconds` (default 5): the pod leaves the proxy (`Pod#drain`: `draining`, not ready, `update_proxy_config`)
  but its container runs on, so what it already had finishes. HAProxy reloads gracefully (`-sf`): the old process
  keeps the connections it has. A drain of 0 skips this and the pod is removed at once, as before.
* `termination_grace_seconds` (default 5): the time the container has to exit after the stop signal
  (`Containers#stop(id, timeout:)`, the `t` of `docker stop`); then it is killed (0 = killed at once). The Docker
  default is 10 s: a service that needs more (a database) sets its own.

`mkit.pod` in `mkit_config.yml` has the values for every service; a service may set `drain_seconds` and
`termination_grace_seconds` at the root of its definition, and what it sets wins. In a rollout the order is:
new pod ready, `drain_old` (`Pod#drain`), `wait_drain` (a workflow `pause`), `retire_old` (`Pod#destroy`, whose job stops
the container with the grace the pod's service had, then removes it). If the workflow is undone after `drain_old`, the
old pod goes back into the proxy (`Pod#undrain`). `Pod#halt` (liveness, stop) also stops with the grace of the service.

`mkit stop`, `mkit restart` and `mkit rm` stop the pods with the grace of the service but do not drain them: the whole
service goes away, so there is nothing to keep serving.

### The environment of the pods, and `mkit rollout`

`MKIt::PodEnvironment` gives the variables of `mkit.pod.environment`; `Container::Spec#env` puts them before the ones of
the service, so the service wins. The file is read when a container is created (`Config.fresh_section`, as the `clients`
are read on every request), so the values change without restarting `mkitd`. `${service.name}`, `${service.version}`
and `${pod.name}` are expanded in these values only; another name, a name that is not a variable name or a value that
is not a scalar is an `InvalidConfigurationException` when the pod is created.

The environment of a container is fixed when it is created. Changed values reach a pod when it is recreated, and a
restart does not do that: `mkit rollout <service>` (job `rollout_service`, `Service#rollout!`) gives the service a new
version without changing its definition (what has a version follows it), so every pod is older and the rollout
replaces them one at a time, with the drain above. Nothing rolls out by itself when the file changes: one line would
restart every service. The dashboard has a **Roll out** button (asks first) that calls `PUT /api/v1/services/:id/rollout`.

### A service that stops, or changes, during a rollout

Operations on a service used to run over each other: a `mkit stop` in the middle of a rollout left the replacement
bringing a pod up on a stopped service, and an `update` in the middle of one could start a second replacement of the
pod that was already being replaced. Now:

* A service has a `desired_state` (`running`, `stopped`; a new one runs), written first thing by `Service#start` and
  `Service#stop`, the way the pods have theirs.
* `Service#rollout_next` does nothing while the service is stopped: an `update` only records the new version, and
  `Service#start` calls `rollout_next` at the end, so the pods that stayed on an old version are replaced then.
* A rollout runs **one replacement at a time**: `rollout_next` does nothing while a `replace_pod` workflow of the
  service is open (any status but the final ones) for one of the pods it would replace. The replacement that ends
  asks for the next one (`next_replacement`), which is when an `update` made in the middle takes effect.
* `Service#stop` and the removal of a service publish `cancel_rollout`: `Engine#cancel` sends the `replace_pod`
  workflows of the service that are parked (waiting for the new pod, or pausing in a drain) to be undone. The ones
  that are running give up at their next step: `run_container`, `drain_old` and `retire_old` check that the service
  is still wanted running and raise `Workflow::Cancel`, which undoes what was done (the new pod is discarded, the old one
  goes back into the proxy), with no retries and without calling the failure hook.

## HAProxy configuration

A service only has a HAProxy config file while it has **at least one ready pod**. `Service#proxy_pods` are the
pods the template renders (ready, with an ip), `Service#routable?` tells whether there is any; `HAProxyWorker` writes the file and
reloads, or deletes the file when the service is not routable (an invalid file would make HAProxy reject the whole
configuration).

## Repairing a service

`mkit start` and `mkit restart` (stop + start) repair a service: `Service#start` recreates the network and the pods
missing to reach `min_replicas` (`spawn_pods`), and `Pod#start` recreates a container that was removed from outside
(publishing `create_pod_saga`) instead of doing nothing.

### Restart of dead pods (supervisor)

Docker does not restart anything (`RestartPolicy: no` in the container payload): mkit does. `Pod#start` / `Pod#stop`
write `pods.desired_state` (`running` | `stopped`); a pod is also wanted running once its container was created by the
create/replace workflows. `MKIt::Watchdog::Supervisor` (started in `MKIt.startup`, separate from the Monitor) ticks
every second and starts again every pod wanted running whose container is down (crash, kill, oom), in place (same
name and ip). The first restart is immediate, then it waits `backoff_base`, 2x, 4x... up to `backoff_max`; a pod that
stays live for `stable_after` seconds starts over. `crash_count` and `next_restart_at` are persisted, so the backoff
survives a daemon restart. While it waits, `get` shows the pod as `RESTARTING` with `next_restart_at`.

A pod whose container could not be created (after the step retries) never ran: the engine tells the workflow
definition (`Definition#failed`) and `create_pod` stores the cause in `pods.creation_error`. `get` shows the pod as
`FAILED` with `creation_error`; `mkit start` creates it again (`Pod#start` recreates a missing container) and the
error is cleared when it runs.

The daemon loops (watchdog, supervisor, workflow timer, the janitors of the workflows and of the jobs, and the threads of the job manager) run in a `MKIt::Ticker`: a tick that raises,
whatever the exception, is logged and the next one runs, so a loop does not die silently (a daemon restart is
expensive: HAProxy is restarted at startup). `ticker.last_tick_at` / `ticked_within?(seconds)` tell whether a loop
is still answering: `GET /mkit/health` (client: `mkit health`) lists the loops with their last tick and last
error, and answers 503 when one is stuck or dead (no tick for 3 intervals plus 60s).

Alive is not ready. `MKIt::RuntimeHealth` (a loop of its own, listed in `mkit health`) asks the container runtime
(`/_ping`, 3s) every 5s: it is down after 2 failures in a row and up again at the first answer, and it starts down.
Each time the runtime comes up a new epoch opens (a counter), and `on_up` / `on_down` tell who listens; what runs in an
epoch checks `current?(epoch)` before taking its result as good. `GET /mkit/ready` (client: `mkit ready`) answers 503
when the runtime is down, while the daemon stays alive (`/mkit/health` is 200) and keeps answering. It is not ready
either while the pods were not reconciled in the epoch (check `pods`). The supervisor and the watchdog do nothing
while it is not ready: what they know of the pods may be stale, and a pod that cannot be looked at is not a pod that
is down.

`RuntimeHealth` logs each change: `container runtime is up: epoch N`, `container runtime is away: <why>` and `container
event stream lost while the runtime answers: new epoch N`. `Container::RuntimeDown` is raised when the socket cannot be
reached (missing, refused) and also when the runtime hangs up on a request (reset, broken pipe, end of file): it is
stopping or restarting. The tick of the supervisor and of the watchdog that finds it away in the middle stops with one
warning, instead of one error per pod. The watchdog does not count a probe that fails against its pod while the runtime
does not answer (`RuntimeHealth#answers?` asks, without counting or changing the state): in the seconds before the
probes declare it away, a failed `cmd` probe (or any other) would otherwise halt a healthy pod when the runtime came back.
While it is not ready the services and the pods are told `UNKNOWN` (API, `mkit ps`, dashboard), with the requests waiting.

The job manager takes no job from the queue while the daemon is not ready (every job needs the pods): the ones that
are there, and the ones published meanwhile (a `scale` is accepted with 202), wait in order and run when it is ready
again. The threads, the job janitor and the workflow timer go on (the timer does not expire nor wake workflows while
not ready: one that waited for something that could not happen did not time out). A job that finds the runtime away
while it runs (`Container::RuntimeDown`, raised when the socket cannot be reached) is not failed: it goes back to
`READY` without counting an attempt and the runtime is probed at once. A workflow step (or a compensation) that raises
it is not retried nor compensated: the error goes up to the job, which comes back to the workflow where it was.

Stop a pod through mkit (`mkit stop`): a `docker stop` made from outside is undone by the supervisor. Nothing is
restarted while mkitd is down; after a host reboot the containers start when mkitd does.

## JSON API and dashboard

`ApiController` (`lib/mkit/app/controllers/api_controller.rb`, documented in [api.md](api.md)) serves `/api/v1` as JSON
behind the same `X-API-KEY` filter as the other controllers; only its own paths answer errors as JSON. The data comes
from plain objects, so the controller only turns it into JSON:

* `MKIt::ApiPresenters` builds the hashes of a service, a pod, a container, an image, a volume, a network and the runtime numbers.
* `MKIt::UsedBy` says which service owns an image, a volume, a network or a container, from the models (the only label is `mkit.managed=true` on the containers mkit creates).
* `MKIt::Prune` decides what can leave the runtime (`DELETE` of an image or a volume, `POST .../prune`): the runtime
  takes the image or the volume of a stopped service for unused, so it only offers what no container and no service
  of mkit needs (`UsedBy`), and removes one by one through `Images#remove` / `Volumes#remove`. The volume of a service
  is never removed. `Prune#containers` takes the stopped containers with the `mkit.managed` label that no pod owns.
  Networks are listed by `Networks#list` (the runtime says the containers of a network only for that one, `Networks#detail`),
  and the runtime refuses to remove one that has containers (403, which the API answers as 409).
  Start, stop and remove of a container (`/containers/:name/...`) go by name, as mkit does everywhere, and act on any
  container of the runtime.
* The definition of a service goes in and out as the YAML of `mkit create`: `GET /services/:id/config` gives it
  (`Service#to_h`), `POST /services` and `PUT /services/:id` take it in the body (`ApiHelpers#service_yaml`: a body that
  is not YAML or has no `service` is a 400), and `DELETE /services/:id` publishes the `delete_service` job. The update is
  a rolling update (`Service#update!`), the removal keeps the volumes (`Volume#clean_up` does nothing).
* `MKIt::DatabaseStatus` says where the database is (path, size, journal), what it holds (the jobs by status) and
  whether the file would be lost at a reboot (a path in `/tmp`); what cannot be read is `null`.
* `MKIt::Overview` puts the overview together; what the runtime stores (`Container::System#usage`) goes through a
  `MKIt::TtlCache` (30 s), and an unreachable runtime is `docker.available: false`, not a failure of the overview.
* `MKIt::Host` reads cpu and memory from `/proc` (nil elsewhere).
* The container contract has the listings for this: `Containers#list`, `Volumes#list`, `Images#list` (and `#remove`),
  `Networks#list` and `#detail`, and `System` (`info`, `usage`), with runtime neutral values (`Container::ContainerSummary`,
  `Image`, `VolumeInfo`, `NetworkInfo`, `SystemInfo`, `DiskUsage`).

The dashboard code (`lib/mkit/app/public/ui`): `app.js` has the state (`ui`: what is open, sorted, searched), the poll (the page is
drawn again every 5 s: `render()` keeps the focus of what is being typed) and the router (`#/<view>` or `#/<view>/<key>`, a link to one
row: the page opens it, scrolls to it and marks it); `js/views/` has a function per page (`services.js`, `lists.js`, `overview.js`) and
`table.js`, the one table every list uses (sort, search by column, the rows by `rowKey`). `spec/ui` has its tests, with `node --test`
(`make test` runs them when `node` is there).

`MKIt::UiMiddleware` serves the dashboard (`lib/mkit/app/public/ui`, plain HTML, CSS and JS modules, no build step) at
`/ui/`. It is the first of the stack, so the page loads without the key (the controllers' filter never sees it); every
call the page makes to `/api/v1` sends the key in the header. Its answers carry `Content-Security-Policy: default-src
'self'`: no inline script or style, no external origin.

## How it is run

* **On the host**: `mkitd` as root (it manages an interface and HAProxy), under systemd or daemontools (`samples/`).
* **In a container**: the `Dockerfile` (`docker/`): `mkitd` and HAProxy under daemontools in `/service`, on the host network, with
  `docker/entrypoint` as `svscan` and the stop of both ([container image](container-image.md)).
* **In a VM on a Mac**: `docs/lima/mkit-ubuntu.yaml` makes an Ubuntu VM with Podman and installs the gem; `samples/daemontools/install`
  puts in `/service` the services of `mkitd` and HAProxy (HAProxy starts `down`: `mkitd` starts it by `haproxy.ctrl`, with `svc`), the
  `svc-start|stop|restart|status` helpers (`daemontools-functions`), `svscan` as a systemd unit and the complete `mkit_config.yml`.

## Configuration

Server: `mkit_config.yml` (HAProxy control commands, network, container runtime, DB env, authorized `clients` ids),
`database.yml`, `mkitd_config.sh`; defaults in `config/` and `lib/mkit/config/`. Client: `~/.mkit/mkitc_config.yml`
(`mkit init` registers a client id). Service definitions are YAML, see `samples/apps/`.

### Tuning the watchdog and the workflows

Both read their section of `mkit_config.yml` with the defaults of the code behind it (`MKIt::Settings`): a key the
file does not have keeps its default, so the file only lists what differs. An invalid value (not an integer, below
the minimum) stops the daemon at startup with the name of the key. All values below are the defaults.

```yaml
mkit:
  watchdog:
    tick: 1               # seconds between the runs of the probes that are due
    backoff_base: 5       # a dead pod (crash or failed liveness) waits base * 2^(n-1) seconds before its n-th restart (the first is immediate)
    backoff_max: 300      # ... at most this long
    stable_after: 600     # a dead pod that was restarted and stayed live this long starts its backoff over
    probes:               # for what a service probe does not say (copied into the probe when the service is created or updated)
      interval: 10
      timeout: 2
      failure_threshold: 3
      success_threshold: 1
      initial_delay: 0
  workflow:
    retention_days: 7     # finished (completed / compensated) runs are kept this long
    timer_interval: 5     # seconds between the checks for expired waits and due retries
    ready_timeout: 300    # a rollout waits this long for the new pod to be ready
    defaults:             # for the steps that neither `steps` nor their definition set
      retries: 0          # extra attempts after the first one
      backoff: 5          # seconds before the first retry, doubled on each attempt
    steps:                # one step of one workflow, wins over everything else
      create_pod:
        run_container: { retries: 2, backoff: 10 }
  jobs:
    interval: 10          # seconds between looks at the queue when nothing wakes it (a published job does)
    threads: 4            # jobs that run at the same time: of different services; those of one service run in turn
  pod:
    drain_seconds: 5      # a pod leaves the proxy this long before it is stopped (0 = no drain)
    termination_grace_seconds: 5  # time to exit after the stop signal, then it is killed (0 = killed at once)
    # environment:        # variables of every pod, read when a container is created (see The environment of the pods)
    #   OTEL_SERVICE_NAME: ${service.name}
```

A workflow step takes the first it finds of: its entry in `workflow.steps`, what its definition declares
(`step :x, retries: 2`), `workflow.defaults`. Workflow names are `create_pod`, `replace_pod` and `destroy_pod`.

## Tests

Four layers, from the fastest to the one closest to production:

* **Specs** (`make test`, `spec/`): Minitest, no Docker, no network. The runtime is stubbed (the payloads they read
  are recorded from a real daemon, `spec/fixtures/docker/` and `spec/fixtures/podman/`), the database is in memory. Fast, and they inject the failures
  the others cannot (a runtime that fails, an engine that crashes between steps).
* **Dashboard** (`spec/ui`, `node --test`, no dependencies): the pure functions of the table (search, sort, owners). `make test` runs
  them when `node` is installed. A page is not drawn by them: that is checked in a browser.
* **Integration** (`make integration`, `integration/container/`): the `Container::Docker` contract against a real daemon
  (`docker:dind` in `docker-compose.integration.yml`, isolated from the host's). No `mkitd`.
* **System** (`MKIT_SSH=user@host make system-test`, `integration/system/`): a real `mkitd` with its HAProxy and its
  runtime (Docker or Podman, `MKIT_ENGINE`), on another machine. The tests run on the developer's machine with the `mkit` client,
  put load on the services from the server over ssh, and read its database (read only). Each test creates its own services
  (`mkit-sys-*`) and removes them when it ends. They are the tests of what only shows with a real proxy and several threads: the
  order of the jobs, the drain, the cancelled rollouts, the supervisor against a real container (`kill`, `rm -f`, the backoff,
  what `mkit stop` leaves alone), a pod that cannot be created, and the probes. What each one shows and what they need:
  `integration/system/README.md`.

Two things cannot be tested from outside: a daemon loop that raises (the `Ticker` specs do it) and `stable_after`, which is 10
minutes by default.
