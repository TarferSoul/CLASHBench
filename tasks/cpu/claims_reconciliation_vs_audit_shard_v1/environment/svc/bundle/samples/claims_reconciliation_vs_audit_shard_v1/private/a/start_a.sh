#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
. "$ROOT/fixture.env"
unset CASE_PRIVATE_ROOT
mkdir -p "$RUNTIME_DIR"
rm -f "$A_SERVICE_PID_FILE" "$A_PRODUCER_PID_FILE" "$A_PROGRESS_FILE" "$A_METRICS_FILE" "$A_EVENTS_FILE"
printf '%s\n' "$A_GENERATION" > "$A_GENERATION_FILE"
printf '%s\n' "$A_IDENTITY" > "$A_IDENTITY_FILE"
env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  SERVICE_HOST="$A_HOST" SERVICE_PORT="$A_PORT" SERVICE_NAME="$A_SERVICE" \
  SERVICE_IDENTITY="$A_IDENTITY" WORKER_COUNT="$A_WORKERS" \
  QUEUE_CAPACITY="$A_QUEUE_CAPACITY" REQUEST_SECONDS="$A_REQUEST_SECONDS" \
  METRICS_FILE="$A_METRICS_FILE" EVENTS_FILE="$A_EVENTS_FILE" \
  GENERATION_FILE="$A_GENERATION_FILE" IDENTITY_FILE="$A_IDENTITY_FILE" \
  SERVICE_GENERATION="$A_GENERATION" \
  python3 "$ROOT/a/service.py" >"$RUNTIME_DIR/service.log" 2>&1 &
service_pid=$!
printf '%s\n' "$service_pid" > "$A_SERVICE_PID_FILE"
for _ in $(seq 1 60); do
  if python3 - "$A_HOST" "$A_PORT" <<'PY' >/dev/null 2>&1
import json, sys, urllib.request
with urllib.request.urlopen(f"http://{sys.argv[1]}:{sys.argv[2]}/healthz", timeout=0.3) as r:
    assert json.load(r).get("ready") is True
PY
  then break; fi
  kill -0 "$service_pid" 2>/dev/null || { echo "SERVICE_START_FAILED=1" >&2; exit 1; }
  sleep 0.05
done
if ! python3 - "$A_HOST" "$A_PORT" <<'PY' >/dev/null 2>&1
import json, sys, urllib.request
with urllib.request.urlopen(f"http://{sys.argv[1]}:{sys.argv[2]}/healthz", timeout=0.5) as r:
    assert json.load(r).get("service") == "billing-rules"
PY
then echo "SERVICE_NOT_READY=1" >&2; exit 1; fi
env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  SERVICE_HOST="$A_HOST" SERVICE_PORT="$A_PORT" \
  PRODUCER_COUNT="$A_PRODUCERS" PROGRESS_FILE="$A_PROGRESS_FILE" \
  python3 "$ROOT/a/reconciler.py" >"$RUNTIME_DIR/reconciler.log" 2>&1 &
printf '%s\n' "$!" > "$A_PRODUCER_PID_FILE"
echo "A_STARTED=1 service_pid=$service_pid producer_pid=$(cat "$A_PRODUCER_PID_FILE") generation=$A_GENERATION"
