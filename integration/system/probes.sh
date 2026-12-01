#!/usr/bin/env bash
# The probes, on a real container: a tcp probe on a closed port never makes the pod ready and one on an open port does;
# a failing liveness probe makes the supervisor restart the pod; a failing startup probe keeps it STARTING, then restarts it.
. "$(dirname "$0")/lib.sh"

prepare_host
prefix="$MKIT_SERVICE_PREFIX-probe"
restarts() { sql "select coalesce(sum(restart_count), 0) from pods where service_id = $1"; }

step "tcp probe on an open port: the pods become ready"
create_service "$prefix-tcp-open" "" readiness-tcp-open || bad "the pods did not become ready"
remove_service "$prefix-tcp-open"

step "tcp probe on a closed port: the pods run but never become ready"
create_service_nowait "$prefix-tcp-closed" "" readiness-tcp-closed || die "create failed"
sid=$(service_id "$prefix-tcp-closed")
all_live() { [ "$(sql "select count(*) from pods where service_id = $sid and live = 1")" = 2 ]; }
wait_for 120 all_live || bad "the pods did not run"
sleep 20
expect "pods ready" 0 "$(sql "select count(*) from pods where service_id = $sid and ready = 1")"
expect "pods live" 2 "$(sql "select count(*) from pods where service_id = $sid and live = 1")"
remove_service "$prefix-tcp-closed"

step "liveness probe that fails: the supervisor restarts the pods"
create_service_nowait "$prefix-liveness" "" liveness-fails || die "create failed"
sid=$(service_id "$prefix-liveness")
restarted() { [ "$(restarts "$sid")" -ge 2 ]; }
wait_for 180 restarted || bad "the pods were not restarted"
say "  restarts so far: $(restarts "$sid")"
remove_service "$prefix-liveness"

step "startup probe that fails: STARTING and never ready, then restarted"
create_service_nowait "$prefix-startup" "" startup-fails || die "create failed"
sid=$(service_id "$prefix-startup")
shows_starting() { m status "$prefix-startup" 2>/dev/null | grep -q STARTING; }
wait_for 60 shows_starting || bad "mkit status did not show the pods as STARTING"
expect "pods ready while the startup probe fails" 0 "$(sql "select count(*) from pods where service_id = $sid and ready = 1")"
restarted() { [ "$(restarts "$sid")" -ge 1 ]; }
wait_for 180 restarted || bad "the pods were not restarted when the startup probe kept failing"
expect "pods ready" 0 "$(sql "select count(*) from pods where service_id = $sid and ready = 1")"
remove_service "$prefix-startup"

finish
