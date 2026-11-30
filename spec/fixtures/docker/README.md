# Docker fixtures

Payloads answered by a real Docker daemon, read by the `Container::Docker` unit specs through
`spec/support/docker_fixtures.rb`. One directory per Docker API version (`api-<version>/`, the specs read the newest);
`VERSION.json` tells the Docker and API version they were recorded from.

| file | what |
|---|---|
| `inspect_*.json` | `GET /containers/{id}/json`: running and stopped in a network, exited with an error, oom killed, start failed, tty |
| `events_*.json` | `GET /events` for one scenario: lifecycle in a network, exec, oom, start failed, exited, image pull |
| `logs_multiplexed.json` | the raw stream of `GET /containers/{id}/logs` (base64), stdout and stderr frames |

Ids, names, times, addresses (ip and mac) and pids are replaced by stable values, so recording again only changes what Docker
changed.

Recorded with `make capture-fixtures` (`integration/capture_fixtures.rb`, it runs against a throwaway `docker:dind`).
Record again, and commit the diff, when the Docker version changes. Do not edit these files by hand: what a daemon does
not give on demand (missing fields, odd payloads) is written in the specs.
