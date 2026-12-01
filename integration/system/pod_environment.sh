#!/usr/bin/env bash
# The variables of every pod (mkit.pod.environment): a pod gets them with its names expanded, the environment of the
# service wins, and `mkit rollout` gives them to the pods that are running, with requests always in progress.
#
# mkitd has to have these two in mkit.pod.environment (/etc/mkit/mkit_config.yml, or MKIT_CONFIG); it reads the file when
# a container is created, so there is no need to restart it:
#
#   mkit:
#     pod:
#       environment:
#         MKIT_SYS_GLOBAL: ${service.name}/${pod.name}/v${service.version}
#         MKIT_SYS_OVERRIDDEN: from-the-config
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-env"
prepare_host
host "grep -q 'MKIT_SYS_GLOBAL' '$MKIT_CONFIG' && grep -q 'MKIT_SYS_OVERRIDDEN' '$MKIT_CONFIG'" ||
  die "add MKIT_SYS_GLOBAL and MKIT_SYS_OVERRIDDEN to mkit.pod.environment in $MKIT_CONFIG (see the top of this script)"
failed_before=$(failed_jobs)

check_pods() { # SERVICE VERSION
  local pod
  for pod in $(pod_names "$(service_id "$1")"); do
    expect "MKIT_SYS_GLOBAL of $pod" "$1/$pod/v$2" "$(container_env "$pod" MKIT_SYS_GLOBAL)"
    expect "MKIT_SYS_OVERRIDDEN of $pod (the service wins)" from-the-service "$(container_env "$pod" MKIT_SYS_OVERRIDDEN)"
  done
}

step "creating $name"
create_service "$name" || die "$name did not come up"
sid=$(service_id "$name")
ip=$(service_ip "$name")
wait_for 90 answering "$ip" || die "$name does not answer at $ip"
old_pods=$(pod_names "$sid")

step "the pods have the variables, expanded, and the service wins"
check_pods "$name" 1

step "mkit rollout, with $LOAD_WORKERS requests always in progress"
log="$HOST_DIR/load.log"
host "$HOST_DIR/load.sh http://$ip/delay/1 $log $LOAD_WORKERS $HOST_DIR/stop 900" >/dev/null 2>&1 &
load=$!
sleep 15
t_rollout=$(host 'date +%s')
m rollout "$name" >/dev/null || die "rollout failed"
wait_for 300 rollout_done "$sid" || bad "the rollout did not end in time"
sleep 3
host "touch $HOST_DIR/stop"
wait "$load"
summary=$(host "$HOST_DIR/analyze.sh $log $t_rollout")
say "$summary" | sed 's/^/  /'
total=$(say "$summary" | sed -n 's/^requests=\([0-9]*\) .*/\1/p')
failed=$(say "$summary" | sed -n 's/.* failed=\([0-9]*\).*/\1/p')
[ "${total:-0}" -gt 100 ] && ok "the load was real ($total requests)" || bad "too few requests ($total): the load did not run"
expect "requests that failed" 0 "${failed:-?}"

step "every pod is new, and has the variables of the new version"
expect "version of the service" 2 "$(sql "select version from services where id = $sid")"
for pod in $old_pods; do expect "old pod $pod, in the database" 0 "$(sql "select count(*) from pods where name = '$pod'")"; done
expect "pods" 2 "$(sql "select count(*) from pods where service_id = $sid")"
check_pods "$name" 2
expect "jobs that failed" "$failed_before" "$(failed_jobs)"

finish
