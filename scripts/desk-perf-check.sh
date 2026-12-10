#!/bin/sh
# The Mac app's performance budgets (DESIGN.md, Performance), checked on its made-up 600-row sample with the window
# open: idle with five tabs at work, then typing 10 letters a second. The counts are the gate (the conversation's rows
# are not drawn again while nothing in them changes); CPU and memory have room for a shared runner.
# Usage: scripts/desk-perf-check.sh [path to the built Zyx binary]
set -eu
bin=${1:-.build/release/Zyx}
out=$(mktemp -d)
fail=0

# The app's code stays small: today's binary is about 7 MB.
size=$(stat -f %z "$bin")
echo "binary: $((size / 1048576)) MB"
[ "$size" -le $((12 * 1048576)) ] || { echo "over budget: the binary is over 12 MB"; fail=1; }

run() {
  name=$1; shift
  env ZYX_DESK_SAMPLE=perf ZYX_OPEN_DESK=1 ZYX_KILO_HOST=perf-none ZYX_DESK_PERF_SECONDS=15 \
    ZYX_DESK_PERF_OUT="$out/$name.json" "$@" "$bin" >/dev/null 2>&1 &
  pid=$!
  # Settling, counting, and room for a slow start.
  for _ in $(seq 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  kill "$pid" 2>/dev/null || true
  [ -s "$out/$name.json" ] || { echo "$name: no report (did the window open?)"; fail=1; return; }
  echo "$name: $(cat "$out/$name.json")"
}

check() {
  name=$1 expr=$2 why=$3
  [ -s "$out/$name.json" ] || return 0
  if ! python3 -c "import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if ($expr) else 1)" "$out/$name.json"; then
    echo "over budget, $name: $why"
    fail=1
  fi
}

run idle ZYX_DESK_WORKING=5
check idle "r['rows_drawn'] <= 2" "the rows were drawn again with nothing new in them"
check idle "r['cpu_percent'] <= 5" "idle CPU over 5%"
check idle "r['footprint_mb'] <= 150" "memory over 150 MB"

run typing ZYX_DESK_WORKING=0 ZYX_DESK_TYPE=10
check typing "r['typed'] >= 100" "the check typed too little to count"
check typing "r['rows_drawn'] <= 2" "typing drew the conversation's rows again"
check typing "r['cpu_percent'] <= 15" "CPU while typing over 15%"

rm -rf "$out"
exit $fail
