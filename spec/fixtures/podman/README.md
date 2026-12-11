# Podman fixtures

The same scenarios and files as `spec/fixtures/docker/` (see its README), answered by a real rootful Podman through
its Docker compatible API (`/run/podman/podman.sock`), read by the `Container::Podman` specs through `PodmanFixtures`
(`spec/support/docker_fixtures.rb`). `api-<version>/VERSION.json` tells the Podman and API version.

Extra files: `inspect_in_default_network.json` (a container started in `bridge`, which it reports as `podman`) and `list_networks.json`.

Extra file: `inspect_at_start_event.json` is the inspect taken when the `start` event of the container was read (the
address of the container must already be there: there is no network `connect` event to wait for).

Recorded on the host that runs Podman, not in a container:

```
MKIT_RUNTIME=podman MKIT_SOCKET=/run/podman/podman.sock bundle exec ruby -Ilib -Iintegration integration/capture_fixtures.rb
```

What Podman answers differently from Docker, as seen in these files: the container is removed with a `remove` event
(Docker: `destroy`) and there are `init`/`cleanup` events; `LogPath` is empty with the journald log driver; images are
named in full (`docker.io/library/alpine:3.20`); a container killed for its memory limit ends with exit code 137 but
`OOMKilled` false and no `oom` event; `/system/df` ignores `type=volume` and gives no driver nor mountpoint for the volumes.
