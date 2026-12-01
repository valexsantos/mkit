#!/usr/bin/env bash
# What the system tests share: reaching the host, creating and removing the services of the tests, waiting, and the
# checks. A test ends with `finish`: 0 when every check held, 1 otherwise. The services it created are removed
# whatever happens.

SYS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=config.sh
. "$SYS_DIR/config.sh"

FAILED=0
CREATED=()
HOST_DIR=""
TMP=$(mktemp -d /tmp/mkit-system-local-XXXXXX)

say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
ok()   { say "  ok    $*"; }
bad()  { say "  FAIL  $*"; FAILED=1; }
die()  { say "ERROR: $*"; exit 2; }

# expect "what" expected actual
expect() {
  if [ "$2" = "$3" ]; then ok "$1 ($3)"; else bad "$1: expected $2, got $3"; fi
}

host() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$MKIT_SSH" "$@"; }
# a read only query to the database of mkitd (no double quotes in it)
sql()  { host "sqlite3 -readonly '$MKIT_DB' \"$1\""; }
m()    { "$MKIT_BIN" "$@"; }

# the helpers that run on the host are copied to a directory of their own, removed at the end
prepare_host() {
  HOST_DIR=$(host 'mktemp -d /tmp/mkit-system-XXXXXX') || die "cannot reach $MKIT_SSH over ssh"
  scp -q -o BatchMode=yes "$SYS_DIR"/host/*.sh "$MKIT_SSH:$HOST_DIR/" || die "cannot copy the helpers to $MKIT_SSH"
  host "chmod +x $HOST_DIR/*.sh"
}

cleanup() {
  local name
  if [ -n "$HOST_DIR" ]; then
    # the directory first: pkill -f matches the command line of this very shell, and ends it
    host "rm -rf '$HOST_DIR'; pkill -f '$HOST_DIR/' 2>/dev/null" >/dev/null 2>&1
  fi
  for name in ${CREATED[@]+"${CREATED[@]}"}; do
    m rm "$name" >/dev/null 2>&1
  done
  # removing a service is a job: wait until it is gone, so that the next run does not find it
  for name in ${CREATED[@]+"${CREATED[@]}"}; do
    wait_for 90 service_gone "$name" || say "WARNING: $name is still there, remove it with: $MKIT_BIN rm $name"
  done
  rm -rf "$TMP"
}

service_gone() { [ -z "$(m status 2>/dev/null | awk -v n="$1" '$2 == n')" ]; }
trap cleanup EXIT

# the definition of a service of the tests: a name, a tag (a new tag is an update that changes the version), the image
# and the probes (a file of probes/, without the extension)
render() {
  local image=${3:-mccutchen/go-httpbin} probes=${4:-readiness-http}
  sed -e "s/__NAME__/$1/g" -e "s/__TAG__/$2/g" -e "s#__IMAGE__#$image#g" "$SYS_DIR/service.yml" |
    awk -v f="$SYS_DIR/probes/$probes.yml" '/^__PROBES__$/ { while ((getline line < f) > 0) print line; next } { print }' \
      > "$TMP/$1-$2.yml"
  echo "$TMP/$1-$2.yml"
}

# create_service NAME [IMAGE [PROBES]]: and waits for the pods to be ready; _nowait does not wait
create_service() {
  create_service_nowait "$@" || return 1
  wait_ready "$1" 180
}
create_service_nowait() {
  m create "$(render "$1" v1 "${2:-}" "${3:-}")" >/dev/null || return 1
  CREATED+=("$1")
}

# update_service NAME TAG [IMAGE [PROBES]]
update_service() { m update "$(render "$1" "$2" "${3:-}" "${4:-}")" >/dev/null; }

# removes a service of the test before the end, and waits until it is gone
remove_service() {
  local keep=() n
  m rm "$1" >/dev/null 2>&1
  wait_for 90 service_gone "$1" || bad "$1 is still there after rm"
  for n in ${CREATED[@]+"${CREATED[@]}"}; do [ "$n" != "$1" ] && keep+=("$n"); done
  CREATED=(${keep[@]+"${keep[@]}"})
}

service_id() { sql "select id from services where name='$1'"; }
service_ip() { m status "$1" 2>/dev/null | awk -v n="$1" '$2 == n {print $3}'; }

# polls a command until it succeeds: wait_for SECONDS command args...
wait_for() {
  local limit=$1 waited=0
  shift
  while [ "$waited" -lt "$limit" ]; do
    "$@" && return 0
    sleep 1
    waited=$((waited + 1))
  done
  return 1
}

# every pod of the service ready (n/n)
ready_pods() { [ "$(m status "$1" 2>/dev/null | awk -v n="$1" '$2 == n {print $6}')" = "2/2" ]; }
wait_ready() { wait_for "$2" ready_pods "$1"; }

# the rollout is over: both pods on the version of the service and ready, and no replacement still open
rollout_done() {
  [ "$(sql "select count(*) from pods p join services s on s.id = p.service_id where s.id = $1 and (p.version != s.version or p.ready = 0)")" = 0 ] &&
    [ "$(sql "select count(*) from pods where service_id = $1")" = 2 ] &&
    [ "$(open_replacements "$1")" = 0 ]
}
open_replacements() {
  sql "select count(*) from workflow_runs where service_id = $1 and name = 'replace_pod' and status in ('RUNNING','WAITING','RETRYING','COMPENSATING')"
}
replacement_open() { [ "$(open_replacements "$1")" != 0 ]; }
# the service answers through the proxy (mkit says ready before the proxy has loaded a new service)
answering() { [ "$(host "curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://$1/")" = 200 ]; }
# the pods of a service, a field of a pod, and the state of its container (running, exited, missing...)
pod_names() { sql "select name from pods where service_id = $1 order by id"; }
pod_field() { sql "select $2 from pods where name = '$1'"; }
container_state() {
  local state
  state=$(host "docker inspect -f '{{.State.Status}}' $1 2>/dev/null") || state=missing
  echo "$state"
}
# the value of a variable in the environment of the container of a pod (empty when it does not have it)
container_env() { host "docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' $1 2>/dev/null" | sed -n "s/^$2=//p"; }
pod_running() { [ "$(container_state "$1")" = running ]; }
failed_jobs() { sql "select count(*) from mkit_jobs where status = 'FAILED'"; }

finish() {
  if [ "$FAILED" = 0 ]; then say; say "PASSED"; else say; say "FAILED"; exit 1; fi
}
