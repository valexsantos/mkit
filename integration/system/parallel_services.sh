#!/usr/bin/env bash
# The rollouts of two services together: the jobs of one service never run together, no job fails, both rollouts end.
# (That jobs of different services do run together is only reported: it depends on mkit.jobs.threads.)
. "$(dirname "$0")/lib.sh"

a="$MKIT_SERVICE_PREFIX-par-a"
b="$MKIT_SERVICE_PREFIX-par-b"
prepare_host
step "creating $a and $b"
create_service "$a" || die "$a did not come up"
create_service "$b" || die "$b did not come up"
sid_a=$(service_id "$a")
sid_b=$(service_id "$b")
failed_before=$(failed_jobs)
jobs_log="$HOST_DIR/jobs.log"
host "nohup $HOST_DIR/watch_jobs.sh $jobs_log 600 $MKIT_DB >/dev/null 2>&1 &"

step "updating both together"
update_service "$a" "together" || die "update of $a failed"
update_service "$b" "together" || die "update of $b failed"
wait_for 400 rollout_done "$sid_a" || bad "the rollout of $a did not end in time"
wait_for 400 rollout_done "$sid_b" || bad "the rollout of $b did not end in time"
sleep 2

step "what the job manager did"
# a line is "epoch service:count service:count...": a count above 1 is two jobs of one service together
together=$(host "awk '{for (i = 2; i <= NF; i++) {split(\$i, p, \":\"); if (p[2] > 1) bad++}} END {print bad + 0}' $jobs_log")
expect "moments with two jobs of one service together" 0 "$together"
several=$(host "awk 'NF > 2 {n++} END {print n + 0}' $jobs_log")
say "  info  moments with jobs of two services in progress together: $several (depends on mkit.jobs.threads)"
expect "pods not on the last version, $a" 0 "$(sql "select count(*) from pods p join services s on s.id = p.service_id where s.id = $sid_a and p.version != s.version")"
expect "pods not on the last version, $b" 0 "$(sql "select count(*) from pods p join services s on s.id = p.service_id where s.id = $sid_b and p.version != s.version")"
expect "jobs that failed" "$failed_before" "$(failed_jobs)"

finish
