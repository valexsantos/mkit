#!/usr/bin/env bash
# RUNS rollouts of a service of two pods, with requests always in progress: none may fail.
. "$(dirname "$0")/lib.sh"

name="$MKIT_SERVICE_PREFIX-load"
prepare_host
step "creating $name"
create_service "$name" || die "$name did not come up"
sid=$(service_id "$name")
ip=$(service_ip "$name")
say "  service $sid at $ip"
t_ready=$(date +%s)
wait_for 90 answering "$ip" || die "$name does not answer at $ip"
say "  info  the proxy answered $(($(date +%s) - t_ready)) s after mkit said the pods were ready (a new service waits for the proxy to reload)"

run=1
while [ "$run" -le "$RUNS" ]; do
  step "rollout $run of $RUNS, with $LOAD_WORKERS requests always in progress"
  log="$HOST_DIR/load-$run.log"
  host "$HOST_DIR/load.sh http://$ip/delay/1 $log $LOAD_WORKERS $HOST_DIR/stop-$run 900" >/dev/null 2>&1 &
  load=$!
  sleep 15 # the load is at full when the update comes
  t_update=$(host 'date +%s')
  update_service "$name" "run$run" || die "update failed"
  wait_for 300 rollout_done "$sid" || bad "the rollout did not end in time"
  sleep 3
  host "touch $HOST_DIR/stop-$run"
  wait "$load"
  summary=$(host "$HOST_DIR/analyze.sh $log $t_update")
  say "$summary" | sed 's/^/  /'
  total=$(say "$summary" | sed -n 's/^requests=\([0-9]*\) .*/\1/p')
  failed=$(say "$summary" | sed -n 's/.* failed=\([0-9]*\).*/\1/p')
  [ "${total:-0}" -gt 100 ] && ok "the load was real ($total requests)" || bad "too few requests ($total): the load did not run"
  expect "requests that failed" 0 "${failed:-?}"
  run=$((run + 1))
done

finish
