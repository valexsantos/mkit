#!/usr/bin/env bash
# A container removed from outside (docker rm -f) is created again by the supervisor, once, and the pod serves again.
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-recreate"
prepare_host
step "creating $name"
create_service "$name" || die "$name did not come up"
sid=$(service_id "$name")
pod=$(pod_names "$sid" | sed -n 1p)

step "docker rm -f $pod"
host "docker rm -f $pod" >/dev/null
wait_for 120 pod_running "$pod" || bad "the container of $pod was not created again"
wait_ready "$name" 120 || bad "the service is not ready again"
expect "containers with that name" 1 "$(host "docker ps -aq --filter name=$pod | wc -l" | tr -d ' ')"
expect "pods of the service" 2 "$(sql "select count(*) from pods where service_id = $sid")"
expect "the pod is the same (same name, not a new one)" 1 "$(sql "select count(*) from pods where name = '$pod'")"
expect "pod that serves again, ready" 1 "$(pod_field "$pod" ready)"

finish
