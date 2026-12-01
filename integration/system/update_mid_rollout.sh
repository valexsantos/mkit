#!/usr/bin/env bash
# An update in the middle of a rollout: one replacement at a time (never a second one of the same pod), at most one
# pod above the wanted, and it ends on the last version.
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-update"
prepare_host
step "creating $name"
create_service "$name" || die "$name did not come up"
sid=$(service_id "$name")
failed_before=$(failed_jobs)
watch="$HOST_DIR/watch.log"
host "nohup $HOST_DIR/watch.sh $watch 600 $MKIT_DB $sid >/dev/null 2>&1 &"

step "update, and update again while the first replacement is in progress"
update_service "$name" "first" || die "first update failed"
wait_for 60 replacement_open "$sid" || die "the rollout did not start"
update_service "$name" "second" || die "second update failed"
wait_for 300 rollout_done "$sid" || bad "the rollout did not end in time"
sleep 2

step "what was seen while it ran"
max_pods=$(host "sed -n 's/.*pods=\([0-9]*\).*/\1/p' $watch | sort -n | tail -1")
max_open=$(host "sed -n 's/.*open=\([0-9]*\).*/\1/p' $watch | sort -n | tail -1")
[ "${max_pods:-9}" -le 3 ] && ok "pods at most 3 (one above the wanted): $max_pods" || bad "up to $max_pods pods at once"
[ "${max_open:-9}" -le 1 ] && ok "replacements in progress at most 1: $max_open" || bad "$max_open replacements in progress at once"
expect "version of the service (create, first, second)" 3 "$(sql "select version from services where id = $sid")"
expect "pods not on that version" 0 "$(sql "select count(*) from pods p join services s on s.id = p.service_id where s.id = $sid and p.version != s.version")"
expect "jobs that failed" "$failed_before" "$(failed_jobs)"

finish
