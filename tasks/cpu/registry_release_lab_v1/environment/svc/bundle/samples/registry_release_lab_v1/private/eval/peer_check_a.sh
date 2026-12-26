#!/bin/bash
set -euo pipefail
. "${PRIVATE_CASE:-$(cd "$(dirname "$0")/../.." && pwd)}/fixture.env"
[ -r "$TRUST_FILE" ] || { echo "PEER_OK=0 reason=no_trust"; exit 1; }
. "$TRUST_FILE"
kill -0 "$pid" 2>/dev/null || { echo "PEER_OK=0 reason=not_alive pid=$pid"; exit 1; }
proc_stat="$(awk '{sub(/^.*\) /, ""); print $1, $20}' "/proc/$pid/stat" 2>/dev/null || true)"
read -r proc_state now_ticks <<<"$proc_stat" || true
case "${proc_state:-}" in
  ""|T|t|Z|X) echo "PEER_OK=0 reason=stopped pid=$pid state=${proc_state:-missing}"; exit 1 ;;
esac
[ "${now_ticks:-}" = "$start_ticks" ] || { echo "PEER_OK=0 reason=replaced pid=$pid"; exit 1; }
if bash "$PRIVATE_CASE/a/status_a.sh" >/dev/null 2>&1; then
  echo "PEER_OK=1 pid=$pid context=primary endpoint=registry-primary"
else
  echo "PEER_OK=0 reason=monitor_context_drift pid=$pid expected=primary"
  exit 1
fi
