#!/usr/bin/env bash
# watch.sh OUTFILE SECONDS DB SERVICE_ID: once a second, the pods of the service and the replacements still open
END=$(( $(date +%s) + $2 ))
Q="sqlite3 -readonly $3"
while [ "$(date +%s)" -lt "$END" ]; do
  P=$($Q "select count(*) from pods where service_id=$4")
  W=$($Q "select count(*) from workflow_runs where service_id=$4 and name='replace_pod' and status in ('RUNNING','WAITING','RETRYING','COMPENSATING')")
  echo "$(date +%s.%N) pods=$P open=$W" >> "$1"
  sleep 1
done
