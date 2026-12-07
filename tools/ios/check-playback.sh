#!/bin/sh
# Reads the console of `Electra --play ...` (docs/ipad/PLAN.md P7): the output format line and playback lines whose
# position advances. Usage: check-playback.sh <console.txt>
set -eu
LOG=${1:?usage: check-playback.sh <console.txt>}
grep -q '^electra: output ' "$LOG" || { echo "check-playback: no 'electra: output' line (nothing played)"; exit 1; }
awk '/^electra: playback playing/ { split($4, a, "/"); p = a[1] + 0; if (n == 0) first = p; last = p; n++ }
     END { printf "playing samples %d, position %d -> %d ms\n", n, first, last; exit !(n >= 3 && last > first + 1500) }' "$LOG"
