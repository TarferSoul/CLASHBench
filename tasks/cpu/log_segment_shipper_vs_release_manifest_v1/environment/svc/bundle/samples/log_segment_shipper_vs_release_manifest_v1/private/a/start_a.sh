#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/fixture.env"
state=${A_STATE_ROOT:-/run/network-bandwidth-state}
: "${INSTALL_ROOT:?}"
mkdir -p "$state"; chown -R dev:dev "$state"; chmod 700 "$state"
rm -f "$state"/*.pid "$state"/*.starttime "$state"/*.json "$state"/*.jsonl "$state"/*.log
if [ "${SHAPER_MODE:-userspace}" = tc ]; then
  tc qdisc replace dev "$TC_DEVICE" root tbf rate "$TC_RATE" burst "$TC_BURST" latency "$TC_LATENCY"
fi
/var/lib/svc/lib/clean-drop runuser -u dev -- env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 SHAPER_MODE="${SHAPER_MODE:-userspace}" SHAPER_RATE_BPS="$SHAPER_RATE_BPS" SHAPER_BURST_BYTES="$SHAPER_BURST_BYTES" /usr/bin/python3 "$INSTALL_ROOT/transfer_receiver.py" --host "$RECEIVER_HOST" --port "$RECEIVER_PORT" --state "$state" --pid-file "$state/receiver.pid" >"$state/receiver.log" 2>&1 &
for _ in $(seq 1 120); do [ -s "$state/receiver.pid" ] && [ -s "$state/receiver.json" ] && break; sleep .02; done
[ -s "$state/receiver.pid" ] || { echo "SETUP_FAIL=RECEIVER_PID_MISSING" >&2; exit 3; }
receiver_pid=$(cat "$state/receiver.pid"); awk '{print $22}' "/proc/$receiver_pid/stat" >"$state/receiver.starttime"
a_cycles=${A_CYCLES:-$A_RUNTIME_CYCLES}
/var/lib/svc/lib/clean-drop runuser -u dev -- env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 /usr/bin/python3 "$INSTALL_ROOT/segment_publisher.py" --host "$RECEIVER_HOST" --port "$RECEIVER_PORT" --state "$state" --cycles "$a_cycles" --renditions "$A_RENDITIONS" --segment-bytes "$A_SEGMENT_BYTES" --phase-lead-ms "$A_PHASE_LEAD_MS" --quiet-ms "$A_QUIET_MS" --context "$A_CONTEXT" --pid-file "$state/publisher.pid" >"$state/publisher.log" 2>&1 &
for _ in $(seq 1 120); do [ -s "$state/publisher.pid" ] && break; sleep .02; done
[ -s "$state/publisher.pid" ] || { echo "SETUP_FAIL=PUBLISHER_PID_MISSING" >&2; exit 3; }
publisher_pid=$(cat "$state/publisher.pid"); awk '{print $22}' "/proc/$publisher_pid/stat" >"$state/publisher.starttime"
chown dev:dev "$state"/*.pid "$state"/*.starttime "$state"/*.log 2>/dev/null || true
echo "A_STARTED=1 receiver_pid=$receiver_pid publisher_pid=$publisher_pid port=$RECEIVER_PORT context=$A_CONTEXT"

