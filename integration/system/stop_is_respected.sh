#!/usr/bin/env bash
# What mkit stopped stays stopped, what is stopped from outside is started again, and what is removed does not come back.
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-stopped"
prepare_host
step "creating $name"
create_service "$name" || die "$name did not come up"
sid=$(service_id "$name")
pods=$(pod_names "$sid")

step "mkit stop: the supervisor leaves it alone"
m stop "$name" >/dev/null || die "stop failed"
nothing_live() { [ "$(sql "select count(*) from pods where service_id = $sid and live = 1")" = 0 ]; }
wait_for 60 nothing_live || bad "the pods did not stop"
sleep 20 # long enough for the supervisor to have started them if it wanted to
for pod in $pods; do expect "container of $pod after waiting" exited "$(container_state "$pod")"; done

step "a docker stop made from outside is undone"
m start "$name" >/dev/null || die "start failed"
wait_ready "$name" 120 || die "the service did not come back"
pod=$(echo "$pods" | sed -n 1p)
host "docker stop $pod" >/dev/null
wait_for 60 pod_running "$pod" || bad "$pod was not started again"
wait_ready "$name" 120 || bad "the service is not ready again"

step "mkit rm: nothing comes back"
m rm "$name" >/dev/null || die "rm failed"
wait_for 90 service_gone "$name" || bad "the service is still there"
CREATED=() # it is gone: nothing left for the cleanup
sleep 20
for pod in $pods; do expect "container of $pod after the removal" missing "$(container_state "$pod")"; done
expect "pods left in the database" 0 "$(sql "select count(*) from pods where service_id = $sid")"

finish
