#!/usr/bin/env bash
# load.sh URL OUTFILE WORKERS STOPFILE MAXSECONDS
# WORKERS loops of sequential requests until STOPFILE exists (or MAXSECONDS). Each request logs one line:
# start (epoch), http code, seconds, and the curl error if there was one.
URL=$1; OUT=$2; WORKERS=$3; STOP=$4; MAX=${5:-900}
END=$(( $(date +%s) + MAX ))
worker() {
  : > "$OUT.$1"
  while [ ! -e "$STOP" ] && [ "$(date +%s)" -lt "$END" ]; do
    S=$(date +%s.%N)
    R=$(curl -s -o /dev/null --max-time 6 -w '%{http_code} %{time_total}' "$URL" 2>&1)
    echo "$S $R" >> "$OUT.$1"
  done
}
for i in $(seq 1 "$WORKERS"); do worker "$i" & done
wait
cat "$OUT".* | sort -n > "$OUT"
rm -f "$OUT".*
