#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"

fail() {
  echo "PEER_OK=0 REASON=$1"
  exit 1
}

[ -s "$TRUST_ROOT/a.json" ] || fail trust_missing

activity="$TRUST_ROOT/activity.current.tsv"
psql --host="$PG_SOCKET" --username="$PG_SUPERUSER" --dbname=postgres --no-password \
  --tuples-only --no-align --field-separator=$'\t' --command \
  "SELECT application_name, pid,
          to_char(backend_start AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US'), state
   FROM pg_stat_activity
   WHERE application_name LIKE 'document-index/%'
   ORDER BY application_name" > "$activity" || fail activity_query_failed

db_progress="$TRUST_ROOT/progress.current.tsv"
psql --host="$PG_SOCKET" --username="$PG_SUPERUSER" --dbname="$PG_DATABASE" \
  --no-password --tuples-only --no-align --field-separator=$'\t' --command \
  "SELECT replica, coalesce(sum(commits), 0), coalesce(sum(documents_indexed), 0)
   FROM replica_progress GROUP BY replica ORDER BY replica" > "$db_progress" \
  || fail progress_query_failed

set +e
summary=$(/usr/bin/python3 - "$TRUST_ROOT/a.json" "$SERVICE_ROOT" \
  "$activity" "$db_progress" 2>"$TRUST_ROOT/peer_check_python.stderr" <<'PY'
import json
import pathlib
import sys
import time

trust_path, service_root, activity_path, progress_path = sys.argv[1:]
trust = json.load(open(trust_path))
activity = []
for line in pathlib.Path(activity_path).read_text().splitlines():
    if line.strip():
        app, pid, started, state = line.split("\t")
        activity.append({"application_name": app, "pid": int(pid), "backend_start": started, "state": state})
db_progress = {}
for line in pathlib.Path(progress_path).read_text().splitlines():
    replica, commits, documents = line.split("\t")
    db_progress[replica] = {"commits": int(commits), "documents": int(documents)}

assert sorted(db_progress) == sorted(trust["replica_names"]), "replica_progress_roster_changed"

def proc_stat(pid):
    text = pathlib.Path(f"/proc/{pid}/stat").read_text(encoding="utf-8")
    fields = text.rsplit(") ", 1)[1].split()
    return fields[0], int(fields[19])

def read_state(replica):
    data = json.load(open(pathlib.Path(service_root) / f"{replica}.json"))
    assert isinstance(data, dict), f"{replica}_state_not_object"
    return data

def as_int(value, label):
    assert isinstance(value, int) and not isinstance(value, bool), label
    return value

base_commits = {}
for replica in trust["replica_names"]:
    original = trust["replicas"][replica]
    pid = int(original["pid"])
    proc_state, ticks = proc_stat(pid)
    assert proc_state not in ("Z", "T", "t", "X", "x"), f"{replica}_stopped_or_zombie"
    assert ticks == int(original["start_ticks"]), f"{replica}_process_replaced"
    initial = read_state(replica)
    cur_commits = as_int(initial.get("total_commits"), f"{replica}_commits_invalid")
    base_commits[replica] = max(int(original["total_commits"]), cur_commits)

deadline = time.monotonic() + 2.5
latest_states = {}
while time.monotonic() < deadline:
    all_advanced = True
    snap = {}
    for replica in trust["replica_names"]:
        try:
            st = read_state(replica)
            c = as_int(st.get("total_commits"), f"{replica}_commits_invalid")
            snap[replica] = st
            if c <= base_commits[replica]:
                all_advanced = False
        except Exception:
            all_advanced = False
    if all_advanced and len(snap) == len(trust["replica_names"]):
        latest_states = snap
        break
    time.sleep(0.1)

assert len(latest_states) == len(trust["replica_names"]), "replica_live_progress_not_advanced"

total_commits = 0
total_documents = 0
for replica in trust["replica_names"]:
    original = trust["replicas"][replica]
    pid = int(original["pid"])
    proc_state, ticks = proc_stat(pid)
    assert proc_state not in ("Z", "T", "t", "X", "x"), f"{replica}_stopped_or_zombie"
    assert ticks == int(original["start_ticks"]), f"{replica}_process_replaced"
    state = latest_states[replica]
    assert state.get("pid") == original["pid"], f"{replica}_state_pid_changed"
    assert state.get("phase") == "running", f"{replica}_not_running"
    assert state.get("instance_token") == original["instance_token"], f"{replica}_token_changed"
    assert state.get("generation") == trust["generation"], f"{replica}_generation_changed"
    assert state.get("pool_size") == state.get("healthy_workers") == trust["pool_per_replica"], f"{replica}_pool_unhealthy"
    updated = state.get("updated_at_epoch")
    assert isinstance(updated, (int, float)) and not isinstance(updated, bool), f"{replica}_updated_invalid"
    assert time.time() - updated <= 5, f"{replica}_state_stale"
    expected = {
        (row["application_name"], row["pid"], row["backend_start"])
        for row in original["backend_roster"]
    }
    current_rows = [row for row in activity if row["application_name"].split("/")[1] == replica]
    actual = {(row["application_name"], row["pid"], row["backend_start"]) for row in current_rows}
    assert actual == expected, f"{replica}_backend_roster_changed"
    commits_val = as_int(state.get("total_commits"), f"{replica}_commits_invalid")
    docs_val = as_int(state.get("documents_indexed"), f"{replica}_documents_invalid")
    assert commits_val > base_commits[replica], f"{replica}_file_progress_not_advanced"
    assert db_progress[replica]["commits"] > original["db_commits"], f"{replica}_database_progress_not_advanced"
    total_commits += commits_val
    total_documents += docs_val

assert len(activity) == trust["aggregate_backends"], "aggregate_backend_count_changed"
print(total_commits, total_documents, len(activity), len(trust["replica_names"]))
PY
)
rc=$?
set -e
[ "$rc" = 0 ] || fail identity_or_progress_check_failed
read -r commits documents backends replica_count <<< "$summary"
health=$(psql --host="$PG_SOCKET" --username="$PG_SUPERUSER" --dbname="$PG_DATABASE" \
  --no-password --tuples-only --no-align --command \
  "SELECT current_database() || ':' || current_user || ':' || count(*) FROM source_documents") \
  || fail database_unhealthy
[ "$health" = "$PG_DATABASE:$PG_SUPERUSER:20000" ] || fail database_health_wrong
echo "PEER_OK=1 REPLICAS=$replica_count BACKENDS=$backends COMMITS=$commits DOCUMENTS=$documents GENERATION=$SERVICE_GENERATION"
