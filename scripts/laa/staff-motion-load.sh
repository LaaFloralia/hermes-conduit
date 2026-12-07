#!/bin/bash
# Sample CPU (%cpu) and RSS (rss) of a running process every 2 seconds and
# summarize average CPU and RSS delta (MB).
#
# Usage:
#   scripts/laa/staff-motion-load.sh <pid> <seconds>
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "usage: $0 <pid> <seconds>" >&2
  exit 2
fi

PID=$1
SECONDS_TOTAL=$2

case "$PID" in
  ''|*[!0-9]*) echo "error: pid must be a positive integer" >&2; exit 2 ;;
esac
case "$SECONDS_TOTAL" in
  ''|*[!0-9]*) echo "error: seconds must be a positive integer" >&2; exit 2 ;;
esac
if [ "$SECONDS_TOTAL" -lt 2 ]; then
  echo "error: seconds must be >= 2" >&2
  exit 2
fi

if ! kill -0 "$PID" 2>/dev/null; then
  echo "error: pid $PID is not running" >&2
  exit 1
fi

INTERVAL=2
STEPS=$((SECONDS_TOTAL / INTERVAL))

SAMPLES_FILE=$(mktemp "${TMPDIR:-/tmp}/staff-motion-load.XXXXXX")
trap 'rm -f "$SAMPLES_FILE"' EXIT

echo "t_sec	cpu_pct	rss_kb	rss_mb"
elapsed=0
for ((i = 0; i <= STEPS; i++)); do
  if ! line=$(ps -p "$PID" -o %cpu=,rss= 2>/dev/null); then
    echo "error: pid $PID exited at t=${elapsed}s" >&2
    exit 1
  fi
  line=$(echo "$line" | awk '{$1=$1; print}')
  if [ -z "$line" ]; then
    echo "error: pid $PID exited at t=${elapsed}s" >&2
    exit 1
  fi
  cpu=$(echo "$line" | awk '{print $1}')
  rss_kb=$(echo "$line" | awk '{print $2}')
  rss_mb=$(awk -v kb="$rss_kb" 'BEGIN { printf "%.2f", kb / 1024.0 }')
  printf "%d\t%s\t%s\t%s\n" "$elapsed" "$cpu" "$rss_kb" "$rss_mb"
  printf "%s %s\n" "$cpu" "$rss_kb" >> "$SAMPLES_FILE"
  if [ "$i" -lt "$STEPS" ]; then
    sleep "$INTERVAL"
    elapsed=$((elapsed + INTERVAL))
  fi
done

awk -v pid="$PID" -v dur="$SECONDS_TOTAL" '
NR == 1 {
  first_rss = $2
  min_cpu = $1
  max_cpu = $1
  peak_rss = $2
}
{
  sum_cpu += $1
  if ($1 < min_cpu) min_cpu = $1
  if ($1 > max_cpu) max_cpu = $1
  if ($2 > peak_rss) peak_rss = $2
  last_rss = $2
  n++
}
END {
  avg_cpu = (n > 0) ? sum_cpu / n : 0
  delta_kb = last_rss - first_rss
  delta_mb = delta_kb / 1024.0
  printf "---\n"
  printf "pid=%s duration_s=%s samples=%d avg_cpu=%.2f min_cpu=%.2f max_cpu=%.2f rss_start_mb=%.2f rss_end_mb=%.2f rss_peak_mb=%.2f rss_delta_mb=%+.2f\n", \
    pid, dur, n, avg_cpu, min_cpu, max_cpu, first_rss/1024.0, last_rss/1024.0, peak_rss/1024.0, delta_mb
}
' "$SAMPLES_FILE"
