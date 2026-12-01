#!/usr/bin/env bash
# A pod whose container cannot be created (an image that does not exist) is FAILED with the cause, nothing runs, and
# the service recovers once the image is right.
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-failed"
prepare_host
step "creating $name with an image that does not exist"
create_service_nowait "$name" "mkit-sys/no-such-image:never" || die "create failed"
sid=$(service_id "$name")
pods_failed() { [ "$(sql "select count(*) from pods where service_id = $sid and creation_error is not null")" = 2 ]; }
wait_for 240 pods_failed || bad "the pods did not end up FAILED"

step "FAILED, with the cause, and nothing running"
expect "pods with a creation error" 2 "$(sql "select count(*) from pods where service_id = $sid and creation_error is not null")"
expect "pods shown as FAILED by mkit status" 2 "$(m status "$name" | grep -c 'FAILED')"
expect "pods that ran" 0 "$(sql "select count(*) from pods where service_id = $sid and live = 1")"
for pod in $(pod_names "$sid"); do expect "container of $pod" missing "$(container_state "$pod")"; done

step "the image is fixed: the service comes up"
update_service "$name" fixed mccutchen/go-httpbin || die "update failed"
m start "$name" >/dev/null || die "start failed"
wait_for 300 rollout_done "$sid" || bad "the service did not come up with the right image"
expect "pods with a creation error" 0 "$(sql "select count(*) from pods where service_id = $sid and creation_error is not null")"
expect "pods ready" 2 "$(sql "select count(*) from pods where service_id = $sid and ready = 1")"

finish
