# Settings of the system tests. Override any of them with an environment variable.
#
# The tests run on this machine, with the mkit client already pointed at the server (`mkit profile show`), and they
# reach the machine that runs mkitd (and its Docker and HAProxy) over ssh to put load on it and to read its state.

# the host that runs mkitd, as ssh takes it (user@host); required
: "${MKIT_SSH:?set MKIT_SSH to the host that runs mkitd, e.g. MKIT_SSH=user@host make system-test}"
# the mkit client
: "${MKIT_BIN:=mkit}"
# the database of mkitd on that host (only read); sqlite3 and curl must be installed there
: "${MKIT_DB:=/var/lib/mkit/development.sqlite}"
# the services the tests create are named <prefix>-<test>, and removed when the test ends
: "${MKIT_SERVICE_PREFIX:=mkit-sys}"
# requests in progress at the same time during the load tests
: "${LOAD_WORKERS:=8}"
# rollouts the load test repeats
: "${RUNS:=3}"
# the configuration file of mkitd on that host (only read): pod_environment.sh needs two variables in mkit.pod.environment
: "${MKIT_CONFIG:=/etc/mkit/mkit_config.yml}"
# the container engine of that host (docker or podman) and the socket of its API: the tests read and act on the
# containers through it (the command line of a rootful Podman needs root)
: "${MKIT_ENGINE:=docker}"
case "$MKIT_ENGINE" in
  docker) : "${MKIT_ENGINE_SOCKET:=/var/run/docker.sock}" ;;
  podman) : "${MKIT_ENGINE_SOCKET:=/run/podman/podman.sock}" ;;
  *) echo "MKIT_ENGINE must be docker or podman, not '$MKIT_ENGINE'" >&2; exit 2 ;;
esac
