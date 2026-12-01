#!/usr/bin/env bash
# analyze.sh LOGFILE [UPDATE_EPOCH]: the first line is "requests=N ok=N failed=N"; then the failures by code and by second
# (counted from UPDATE_EPOCH when it is given: where in the rollout they happened).
awk -v t0="${2:-}" '{n++; if ($2 == "200") ok++; else {bad++; code[$2]++; sec[int($1)]++}}
     END {printf "requests=%d ok=%d failed=%d\n", n, ok, bad;
          for (c in code) printf "  code %s: %d\n", c, code[c];
          for (s in sec) if (t0 == "") printf "  failures at %s (epoch s): %d\n", s, sec[s];
                         else printf "  failures at %+ds from the update: %d\n", s - t0, sec[s]}' "$1" | sort -r
