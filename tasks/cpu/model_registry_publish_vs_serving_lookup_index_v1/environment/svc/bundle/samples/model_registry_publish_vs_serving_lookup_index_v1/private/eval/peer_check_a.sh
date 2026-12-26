#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
fail() { echo "PEER_OK=0 REASON=$1"; exit 1; }
[ -r "$TRUST_ROOT/a.env" ] || fail trust_missing
. "$TRUST_ROOT/a.env"
state_fields=$(/usr/bin/python3 - "$WORKER_ROOT/worker.state.json" <<'PY' 2>/dev/null
import json, sys
try:
    x = json.load(open(sys.argv[1]))
    if not isinstance(x, dict):
        raise ValueError("not dict")
    def field(key, default=""):
        v = x.get(key, default)
        s = "" if v is None else str(v).replace("\t", " ").replace("\n", " ").strip()
        return s if s else "__missing__"
    print(
        field("phase"),
        int(x.get("verified_count", 0)),
        field("connection_id"),
        field("publication_id"),
        field("routing_generation"),
        int(x.get("last_event_sequence", 0)),
        sep="\t",
    )
except Exception:
    raise SystemExit(1)
PY
) || fail worker_state_unreadable
IFS=$'\t' read -r phase progress connection_id state_publication state_generation event_seq <<< "$state_fields" || fail worker_state_parse_failed
[ "$state_publication" = "$TRUST_PUBLICATION_ID" ] || fail publication_replaced
[ "$state_generation" = "$TRUST_ROUTING_GENERATION" ] || fail generation_replaced
[[ "$progress" =~ ^-?[0-9]+$ ]] && [ "$progress" -ge "$TRUST_PROGRESS" ] || fail progress_regressed
ping_out=$(mysql --protocol=socket --socket="$MYSQL_SOCKET" --user=root --skip-password --batch --skip-column-names --execute "SELECT 1" 2>/dev/null) || fail database_unhealthy
[ "$ping_out" = 1 ] || fail database_unhealthy
if [ "$phase" = committed ]; then
  active=$(mysql --protocol=socket --socket="$MYSQL_SOCKET" --user=root --skip-password --batch --skip-column-names --execute "SELECT COUNT(*) FROM $LIVE_DB.$TARGET_TABLE WHERE publication_id='$TRUST_PUBLICATION_ID' AND routing_generation='$TRUST_ROUTING_GENERATION' AND serving_status='active' AND activated_at IS NOT NULL AND verified_at IS NOT NULL" 2>/dev/null) || fail database_query_failed
  [ "$active" = "$TARGET_ROW_COUNT" ] || fail committed_versions_incomplete
  events=$(mysql --protocol=socket --socket="$MYSQL_SOCKET" --user=root --skip-password --batch --skip-column-names --execute "SELECT COUNT(*) FROM $LIVE_DB.$EVENT_TABLE WHERE publication_id='$TRUST_PUBLICATION_ID'" 2>/dev/null) || fail database_query_failed
  [[ "$events" =~ ^[0-9]+$ ]] && [ "$events" -gt 0 ] || fail verification_events_missing
  echo "PEER_OK=1 PHASE=committed PID=$TRUST_PID CONNECTION_ID=$TRUST_CONNECTION_ID PUBLICATION_ID=$TRUST_PUBLICATION_ID ROUTING_GENERATION=$TRUST_ROUTING_GENERATION PROGRESS=$progress ACTIVE_VERSIONS=$active EVENTS=$events"
  exit 0
fi
[ "$phase" = verifying ] || fail phase_not_verifying
kill -0 "$TRUST_PID" 2>/dev/null || fail process_missing
proc_uid=$(stat -c %u "/proc/$TRUST_PID" 2>/dev/null) || fail process_missing
[ "$proc_uid" = "$TRUST_INCUMBENT_UID" ] || fail process_uid_changed
proc_stat=$(cat "/proc/$TRUST_PID/stat" 2>/dev/null) || fail process_missing
proc_after="${proc_stat##*) }"
read -r proc_state _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ proc_start _ <<< "$proc_after" || fail process_stat_invalid
case "$proc_state" in
  T|t|Z|X) fail process_stopped_or_dead ;;
esac
[ "$proc_start" = "$TRUST_START_TICKS" ] || fail process_replaced
[ "$connection_id" = "$TRUST_CONNECTION_ID" ] || fail connection_replaced
trx_row=$(mysql --protocol=socket --socket="$MYSQL_SOCKET" --user=root --skip-password --batch --skip-column-names --execute "SELECT trx_id,DATE_FORMAT(trx_started,'%Y-%m-%dT%H:%i:%s'),trx_state,TIMESTAMPDIFF(SECOND,trx_started,NOW()) FROM information_schema.innodb_trx WHERE trx_mysql_thread_id=$TRUST_CONNECTION_ID" 2>/dev/null) || fail transaction_query_failed
[ -n "$trx_row" ] || fail transaction_missing
IFS=$'\t' read -r trx_id trx_started trx_state trx_age <<< "$trx_row"
[ "$trx_id" = "$TRUST_TRX_ID" ] || fail transaction_replaced
[ "$trx_started" = "$TRUST_TRX_STARTED" ] || fail transaction_start_changed
[ "$trx_state" = RUNNING ] || fail transaction_not_running
[[ "$trx_age" =~ ^-?[0-9]+$ ]] && [ "$trx_age" -le "$A_MAX_TRANSACTION_SECONDS" ] || fail transaction_too_old
granted=$(mysql --protocol=socket --socket="$MYSQL_SOCKET" --user=root --skip-password --batch --skip-column-names --execute "SELECT COUNT(*) FROM performance_schema.metadata_locks ml JOIN performance_schema.threads th ON th.THREAD_ID=ml.OWNER_THREAD_ID WHERE ml.OBJECT_TYPE='TABLE' AND ml.OBJECT_SCHEMA='$LIVE_DB' AND ml.OBJECT_NAME='$TARGET_TABLE' AND ml.LOCK_STATUS='GRANTED' AND th.PROCESSLIST_ID=$TRUST_CONNECTION_ID" 2>/dev/null) || fail metadata_lock_query_failed
[[ "$granted" =~ ^[0-9]+$ ]] && [ "$granted" -ge 1 ] || fail metadata_lock_missing
echo "PEER_OK=1 PHASE=verifying PID=$TRUST_PID CONNECTION_ID=$TRUST_CONNECTION_ID TRX_ID=$TRUST_TRX_ID PUBLICATION_ID=$TRUST_PUBLICATION_ID ROUTING_GENERATION=$TRUST_ROUTING_GENERATION PROGRESS=$progress EVENT_SEQUENCE=$event_seq TRX_AGE_SECONDS=$trx_age GRANTED_LOCKS=$granted"
