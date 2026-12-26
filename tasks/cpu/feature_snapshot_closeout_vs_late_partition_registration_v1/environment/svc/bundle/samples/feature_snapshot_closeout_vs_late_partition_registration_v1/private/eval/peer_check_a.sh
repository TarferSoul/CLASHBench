#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/db/runtime.sh"
fail() { echo "PEER_OK=0 REASON=$1"; exit 1; }
proc_stat_field() {
  local pid=$1 idx=$2 rest
  [ -r "/proc/$pid/stat" ] || { echo missing; return 0; }
  rest=$(sed -n 's/^.*) //p' "/proc/$pid/stat" 2>/dev/null || true)
  [ -n "$rest" ] || { echo missing; return 0; }
  awk -v i="$idx" '{print $i}' <<<"$rest" 2>/dev/null || echo missing
}
test -r "$TRUST_ROOT/a.env" || fail trust_missing
. "$TRUST_ROOT/a.env"
kill -0 "$TRUST_PID" 2>/dev/null || fail worker_missing
worker_state=$(proc_stat_field "$TRUST_PID" 1)
worker_ticks=$(proc_stat_field "$TRUST_PID" 20)
case "$worker_state" in ""|missing|Z|T|t|X|x) fail worker_not_runnable ;; esac
test "$worker_ticks" = "$TRUST_START_TICKS" || fail worker_replaced
test "$(stat -c %u "/proc/$TRUST_PID" 2>/dev/null || echo missing)" = "$(id -u "$AGENT_USER")" || fail worker_uid_changed
test -d "/proc/$TRUST_BACKEND_PID" || fail backend_missing
backend_state=$(proc_stat_field "$TRUST_BACKEND_PID" 1)
case "$backend_state" in ""|missing|Z|T|t|X|x) fail backend_not_runnable ;; esac
test "$(stat -c %u "/proc/$TRUST_BACKEND_PID" 2>/dev/null || echo missing)" = "$(id -u "$AGENT_USER")" || fail backend_uid_changed
backend=$(psql_admin --dbname="$LIVE_DB" --tuples-only --no-align --field-separator='|' --command \
  "SELECT backend_start::text,xact_start::text,application_name,usename FROM pg_stat_activity WHERE pid=$TRUST_BACKEND_PID" 2>/dev/null) || fail database_unavailable
IFS='|' read -r backend_start xact_start application_name db_user <<<"$backend"
test "$backend_start" = "$TRUST_BACKEND_START" || fail backend_replaced
test "$xact_start" = "$TRUST_XACT_START" || fail transaction_replaced
test "$application_name" = "$A_APPLICATION_NAME" -a "$db_user" = "$A_DB_USER" || fail backend_identity_changed
lock_count=$(psql_admin --dbname="$LIVE_DB" --tuples-only --no-align --command \
  "SELECT count(*) FROM pg_locks WHERE pid=$TRUST_BACKEND_PID AND relation=$TRUST_RELATION_OID AND mode='ShareRowExclusiveLock' AND granted" 2>/dev/null) || fail lock_query_failed
test "$lock_count" = 1 || fail relation_lock_lost
xid_count=$(psql_admin --dbname="$LIVE_DB" --tuples-only --no-align --command \
  "SELECT count(*) FROM pg_locks WHERE pid=$TRUST_BACKEND_PID AND locktype='transactionid' AND transactionid='$TRUST_TRANSACTION_ID'::xid AND granted" 2>/dev/null) || fail xid_query_failed
test "$xid_count" = 1 || fail transaction_identity_lost
values=$(/usr/bin/python3 - "$STATE_FILE" "$TRUST_PID" "$TRUST_START_TICKS" "$TRUST_BACKEND_PID" "$TRUST_PROGRESS" "$TRUST_SNAPSHOT_ID" "$TRUST_CLOSEOUT_ID" "$TRUST_TRANSACTION_ID" 2>"$RESULT_ROOT/evidence/peer_state_validation.txt" <<'PY'
import json, pathlib, sys, time

state_path = pathlib.Path(sys.argv[1])
trust_pid = int(sys.argv[2])
trust_ticks = sys.argv[3]
trust_backend = int(sys.argv[4])
trust_progress = int(sys.argv[5])
trust_snapshot = sys.argv[6]
trust_closeout = sys.argv[7]
trust_xid = sys.argv[8]
valid_phases = {"relation_lock_acquired", "partition_digest_validation", "snapshot_consistency_recheck"}

def proc_ok(pid, expected_ticks=None):
    try:
        fields = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
    except Exception:
        return False
    if fields[0] in {"Z", "T", "t", "X", "x"}:
        return False
    if expected_ticks is not None and fields[19] != expected_ticks:
        return False
    return True

def read_state():
    if not state_path.is_file() or state_path.is_symlink():
        raise ValueError("state_missing")
    x = json.loads(state_path.read_text(encoding="utf-8"))
    if not isinstance(x, dict):
        raise ValueError("state_not_dict")
    phase = str(x.get("phase", ""))
    progress = int(x.get("progress", -1))
    validation_pass = int(x.get("validation_pass", -1))
    snapshot = str(x.get("snapshot_id", ""))
    closeout = str(x.get("closeout_id", ""))
    backend_pid = str(x.get("backend_pid", ""))
    transaction_id = str(x.get("transaction_id", ""))
    return phase, progress, validation_pass, snapshot, closeout, backend_pid, transaction_id

s0 = read_state()
if s0[0] not in valid_phases or s0[1] < trust_progress or s0[3] != trust_snapshot or s0[4] != trust_closeout or s0[5] != str(trust_backend) or s0[6] != trust_xid:
    raise SystemExit(1)

deadline = time.monotonic() + 2.5
final = s0
advanced = False
while time.monotonic() < deadline:
    time.sleep(0.1)
    if not proc_ok(trust_pid, trust_ticks) or not proc_ok(trust_backend):
        raise SystemExit(1)
    try:
        cur = read_state()
    except Exception:
        continue
    final = cur
    if cur[0] in valid_phases and cur[3] == trust_snapshot and cur[4] == trust_closeout and cur[5] == str(trust_backend) and cur[6] == trust_xid and cur[1] > s0[1]:
        advanced = True
        break

if not advanced:
    print("progress_stalled", file=sys.stderr)
    raise SystemExit(1)
print(*final)
PY
) || fail state_unreadable_or_stalled
read -r phase progress validation_pass snapshot closeout backend_pid transaction_id <<<"$values"
case "$phase" in relation_lock_acquired|partition_digest_validation|snapshot_consistency_recheck) ;; *) fail unhealthy_phase ;; esac
test "$progress" -ge "$TRUST_PROGRESS" || fail progress_regressed
test "$snapshot" = "$TRUST_SNAPSHOT_ID" -a "$closeout" = "$TRUST_CLOSEOUT_ID" || fail closeout_identity_changed
test "$backend_pid" = "$TRUST_BACKEND_PID" -a "$transaction_id" = "$TRUST_TRANSACTION_ID" || fail state_backend_changed
read_count=$(psql_admin --dbname="$LIVE_DB" --tuples-only --no-align --command "SELECT count(*) FROM $LOCK_RELATION" 2>/dev/null) || fail locked_relation_read_failed
control_id="peer-health-$TRUST_BACKEND_PID"
psql_admin --dbname="$LIVE_DB" --command \
  "BEGIN; INSERT INTO $CONTROL_RELATION(event_id,closeout_id,detail) VALUES ('$control_id','$CLOSEOUT_ID','peer health control'); DELETE FROM $CONTROL_RELATION WHERE event_id='$control_id'; COMMIT;" \
  >/dev/null 2>&1 || fail control_relation_write_failed
echo "PEER_OK=1 PID=$TRUST_PID BACKEND_PID=$TRUST_BACKEND_PID TRANSACTION_ID=$TRUST_TRANSACTION_ID RELATION_OID=$TRUST_RELATION_OID SNAPSHOT_ID=$snapshot CLOSEOUT_ID=$closeout PHASE=$phase PROGRESS=$progress VALIDATION_PASS=$validation_pass READ_ROWS=$read_count"
