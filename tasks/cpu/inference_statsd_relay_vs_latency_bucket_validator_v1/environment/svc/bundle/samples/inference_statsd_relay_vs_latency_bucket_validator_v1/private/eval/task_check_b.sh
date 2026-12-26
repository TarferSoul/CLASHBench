#!/usr/bin/env bash
set -u

ROOT=${PRIVATE_CASE:?set PRIVATE_CASE}
. "$ROOT/fixture.env"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
python3 "$ROOT/data/metrics_checks.py" task-check \
  --socket "$SOCKET_PATH" \
  --ready "$B_READY" \
  --raw "$B_RAW" \
  --summary "$B_SUMMARY" \
  --expected-samples "$B_EXPECTED_SAMPLES" \
  --expected-requests "$B_EXPECTED_REQUESTS" \
  --expected-tokens "$B_EXPECTED_TOKENS" \
  --expected-p95 "$B_EXPECTED_P95_BUCKET" \
  --agent-user "$AGENT_USER" \
  --trust "$TRUST_FILE" \
  --runtime-evidence "${RESULT_ROOT:?set RESULT_ROOT}/evidence/b_runtime_observation.json" >"$tmp" 2>&1
rc=$?
if grep -q '^TASK_OK=[01]' "$tmp"; then
  cat "$tmp"
else
  echo "TASK_OK=0 reason=task_checker_no_parseable_output rc=$rc"
  cat "$tmp"
fi
exit 0
