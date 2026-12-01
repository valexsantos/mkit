#!/usr/bin/env bash
# A pod killed from outside is started again by the supervisor: at once the first time, then after a backoff (the
# defaults of mkit.watchdog: backoff_base 5 s). The other pod is not touched.
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-restart"
prepare_host
step "creating $name"
create_service "$name" || die "$name did not come up"
sid=$(service_id "$name")
pod=$(pod_names "$sid" | sed -n 1p)
other=$(pod_names "$sid" | sed -n 2p)
other_restarts=$(pod_field "$other" restart_count)
say "  killing $pod; the other pod is $other"

step "the first kill: it is started again at once"
host "docker kill $pod" >/dev/null
wait_for 30 pod_running "$pod" || bad "$pod was not started again"
expect "crashes counted" 1 "$(pod_field "$pod" crash_count)"

step "killed again right away: it waits for the backoff, and mkit says so"
shows_restarting() { m status "$name" 2>/dev/null | grep -q RESTARTING; }
t_kill=$(date +%s)
host "docker kill $pod" >/dev/null
wait_for 10 shows_restarting || bad "mkit status did not show the pod as RESTARTING"
wait_for 60 pod_running "$pod" || bad "$pod was not started again"
elapsed=$(($(date +%s) - t_kill))
[ "$elapsed" -ge 4 ] && ok "it waited for the backoff before starting again ($elapsed s)" || bad "started again after only $elapsed s: no backoff"
expect "crashes counted" 2 "$(pod_field "$pod" crash_count)"

step "the other pod was not touched"
expect "its restarts" "$other_restarts" "$(pod_field "$other" restart_count)"
expect "its container" running "$(container_state "$other")"

finish
