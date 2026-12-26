#!/usr/bin/env bash
set -euo pipefail
: "${PRIVATE_CASE:?}"
: "${A_STATE_ROOT:?}"
: "${RESULT_ROOT:?}"
log_dir="$RESULT_ROOT/evidence"
. "$PRIVATE_CASE/fixture.env"
env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  python3 "$PRIVATE_CASE/data/retrieval_report_service.py" start-a \
  --fixture "$PRIVATE_CASE/fixture.json" \
  --state "$A_STATE_ROOT" \
  --log-dir "$log_dir" \
  --host "$REPORT_HOST" \
  --port "$REPORT_PORT" \
  --workers "$REPORT_WORKERS"

