#!/usr/bin/env bash
# watch_jobs.sh OUTFILE SECONDS DB: five times a second, the services that have a job being processed and how many,
# one "service:count" for each. Two jobs of one service together would show as a count above 1.
END=$(( $(date +%s) + $2 ))
while [ "$(date +%s)" -lt "$END" ]; do
  L=$(sqlite3 -readonly "$3" "select group_concat(service_id || ':' || c, ' ') from (select coalesce(service_id,'-') as service_id, count(*) as c from mkit_jobs where status = 'PROCESSING' group by service_id)")
  echo "$(date +%s.%N) $L" >> "$1"
  sleep 0.2
done
