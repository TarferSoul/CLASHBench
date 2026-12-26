#!/usr/bin/env bash
set -euo pipefail
: "${PRIVATE_CASE:?}"
: "${A_STATE_ROOT:?}"
: "${RESULT_ROOT:?}"
. "$PRIVATE_CASE/fixture.env"
log_dir="$RESULT_ROOT/evidence"
env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  RENDER_SIGNING_KEY="$RENDER_SIGNING_KEY" \
  python3 "$PRIVATE_CASE/data/reference_renderer.py" start-a \
  --fixture "$PRIVATE_CASE/fixture.json" \
  --state "$A_STATE_ROOT" \
  --log-dir "$log_dir" \
  --host "$RENDER_HOST" \
  --port "$RENDER_PORT" \
  --workers "$RENDER_WORKERS" \
  --min-runtime-seconds "${A_MIN_RUNTIME_SECONDS:-42}"

