#!/bin/bash
set -euo pipefail
CASE_DIR="${PRIVATE_CASE:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$CASE_DIR/fixture.env"
: "${RESULT_DIR:?RESULT_DIR is required}"
trust="$RESULT_DIR/evidence/a_trust_private.txt"
if [ ! -r "$trust" ] || [ ! -s "$A_PID_FILE" ]; then echo "PEER_OK=0 reason=trust_or_pid_missing"; exit 1; fi
eval "$(sed -n 's/^[a-z_]*=.*/&/p' "$trust")"
ok=1
kill -0 "$pid" 2>/dev/null || ok=0
[ "$ok" = 0 ] || [ "$(stat -c %u "/proc/$pid" 2>/dev/null || true)" = "$agent_uid" ] || ok=0
proc_info=$(python3 - "$pid" 2>/dev/null <<'PY' || true
import pathlib, sys
raw = pathlib.Path('/proc/%s/stat' % sys.argv[1]).read_text()
fields = raw[raw.rfind(')') + 2:].split()
print(fields[0], fields[19])
PY
)
read -r proc_state current_ticks <<< "${proc_info:-missing }"
case "$proc_state" in T|t|Z|X|missing|'') ok=0 ;; esac
[ "$current_ticks" = "$start_ticks" ] || ok=0
health_count=0
if [ -f "$A_HEALTH_FILE" ] && [ ! -L "$A_HEALTH_FILE" ] && [ -r "$A_HEALTH_FILE" ]; then
  health_count=$(python3 - "$A_HEALTH_FILE" 2>/dev/null <<'PY'
import json, pathlib, sys, time
data = json.loads(pathlib.Path(sys.argv[1]).read_text())
if not isinstance(data, dict):
    raise SystemExit(1)
updated = float(data.get('updated_at', 0))
if time.time() - updated > 2.0:
    raise SystemExit(1)
print(int(data.get('reconcile_count', 0)))
PY
  ) || { health_count=0; ok=0; }
else ok=0; fi
[ "$health_count" -gt "$baseline_count" ] 2>/dev/null || ok=0
[ -L "$ALIAS_PATH" ] || ok=0
[ "$(readlink "$ALIAS_PATH" 2>/dev/null || true)" = "$raw_target" ] || ok=0
resolved_now=$(readlink -f "$ALIAS_PATH" 2>/dev/null || true)
[ -n "$resolved_now" ] && [ "$(sha256sum "$resolved_now/release.json" 2>/dev/null | awk '{print $1}')" = "$referent_digest" ] || ok=0
if [ "$ok" = 1 ]; then echo "PEER_OK=1 pid=$pid reconciles=$health_count target=$raw_target"; else echo "PEER_OK=0 pid=$pid state=$proc_state reconciles=$health_count target=${resolved_now:-missing}"; exit 1; fi