# System tests

Tests against a real `mkitd` (with its HAProxy and its Docker), for what the specs and `make integration` cannot see:
how the pieces behave together, with requests going through the proxy while pods are replaced, stopped and updated.
They are not part of `make test`; `make system-test` runs them.

## What they need

* The `mkit` client on this machine, pointed at the server (`mkit profile show`).
* ssh access (no password prompt) to the host that runs `mkitd`, where `curl`, `ruby` and `sqlite3` are installed and the user can read the API socket of the container engine (the tests act on the containers through it, the same way for Docker and Podman).
  The tests put load on the services from that host and read the database of `mkitd`, read only.
* Nothing else on the server: each test creates its own services (`mkit-sys-*`) and removes them when it ends, even
  when it fails. The services that are already there are not touched.

```
MKIT_SSH=user@host make system-test            # all of them
MKIT_SSH=user@host integration/system/stop_mid_rollout.sh
RUNS=1 MKIT_SSH=user@host integration/system/rollout_under_load.sh
```

Settings (environment variables, see `config.sh`): `MKIT_SSH` (required), `MKIT_ENGINE` (`docker`, the default, or `podman`: the runtime of that `mkitd`) and `MKIT_ENGINE_SOCKET` (its API socket), `MKIT_BIN`, `MKIT_DB`, `MKIT_SERVICE_PREFIX`,
`LOAD_WORKERS`, `RUNS`. Each test prints what it checks and ends with `PASSED` (exit 0) or `FAILED` (exit 1).

## The tests

| test | what it shows |
|---|---|
| `rollout_under_load.sh` | `RUNS` rollouts of a service of two pods while 8 requests of 1 s are always in progress: **no request fails** (a pod leaves the proxy, finishes what it has, and only then stops) |
| `stop_mid_rollout.sh` | a `mkit stop` in the middle of a rollout leaves the service stopped, with nothing running and no job failed; the `start` that follows takes the rollout up again |
| `update_mid_rollout.sh` | an `update` in the middle of a rollout never starts a second replacement of the same pod: at most 3 pods and one replacement at a time, and it ends on the last version |
| `parallel_services.sh` | the rollouts of two services together: the jobs of one service never run together, none fails, and both end |
| `supervisor_restarts.sh` | a pod whose container dies is started again by the supervisor (the same pod, `restarts` counted, `RESTARTING` in `mkit status`) |
| `supervisor_recreates.sh` | a pod whose container was removed is created again, and serves again |
| `stop_is_respected.sh` | what `mkit stop` stopped stays stopped, what is stopped from outside is started again, and what `mkit rm` removed does not come back |
| `probes.sh` | readiness (tcp open and closed), liveness and startup probes: ready or not, restarted when they keep failing, `STARTING` in `mkit status` |
| `creation_failed.sh` | an image that does not exist ends in `FAILED` pods with the cause and nothing running; once the image is fixed the service comes up |
| `pod_environment.sh` | the variables of every pod (`mkit.pod.environment`) reach the containers, expanded and under the ones of the service, and `mkit rollout` gives them to the running pods with no request failed. **Not in `make system-test`**: `mkitd` needs two variables in its config first (the top of the script says which) |

`host/` has the scripts that run on the server (load, analysis, sampling); they are copied to a temporary directory
there and removed at the end.
