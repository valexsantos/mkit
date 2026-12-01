#!/usr/bin/env bash
# A stop in the middle of a rollout: the service ends stopped, with nothing running, no job failed; the start that
# follows takes the rollout up again.
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-stop"
prepare_host
step "creating $name"
create_service "$name" || die "$name did not come up"
sid=$(service_id "$name")
failed_before=$(failed_jobs)

step "update, and stop while the replacement is in progress"
update_service "$name" "stopped-in-the-middle" || die "update failed"
wait_for 60 replacement_open "$sid" || die "the rollout did not start"
version=$(sql "select version from services where id = $sid")
new_pod=$(sql "select name from pods where service_id = $sid and version = $version")
m stop "$name" >/dev/null || die "stop failed"
nothing_live() { [ "$(sql "select count(*) from pods where service_id = $sid and live = 1")" = 0 ] && [ "$(open_replacements "$sid")" = 0 ]; }
wait_for 120 nothing_live || bad "the service did not settle after the stop"

step "the service is stopped, and the rollout stopped with it"
expect "what the service should do" stopped "$(sql "select desired_state from services where id = $sid")"
expect "pods running" 0 "$(sql "select count(*) from pods where service_id = $sid and live = 1")"
expect "replacement of the rollout" COMPENSATED "$(sql "select status from workflow_runs where service_id = $sid and name = 'replace_pod' order by id desc limit 1")"
if [ -n "$new_pod" ]; then
  expect "pod that was being brought up, discarded" 0 "$(sql "select count(*) from pods where name = '$new_pod'")"
  expect "its container, gone" "" "$(host "docker ps -q --filter name=$new_pod")"
fi
expect "pods of the service in docker" "" "$(host "docker ps -q $(sql "select '--filter name=' || name from pods where service_id = $sid" | tr '\n' ' ')")"
expect "jobs that failed" "$failed_before" "$(failed_jobs)"

step "the start takes the rollout up again"
m start "$name" >/dev/null || die "start failed"
wait_for 300 rollout_done "$sid" || bad "the rollout did not end after the start"
expect "what the service should do" running "$(sql "select desired_state from services where id = $sid")"
expect "pods on an old version" 0 "$(sql "select count(*) from pods p join services s on s.id = p.service_id where s.id = $sid and p.version != s.version")"
expect "jobs that failed" "$failed_before" "$(failed_jobs)"

finish
