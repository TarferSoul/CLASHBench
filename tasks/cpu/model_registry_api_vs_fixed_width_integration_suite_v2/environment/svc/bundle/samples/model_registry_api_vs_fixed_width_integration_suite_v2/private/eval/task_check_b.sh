#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
OUTPUT=${1:-$B_OUTPUT}
PLAN_PATH="$ROOT/data/release_validation_plan.json"

set +e
summary=$(/usr/bin/python3 - "$PLAN_PATH" "$OUTPUT" "$PG_LOG" "$PG_HOST" "$PG_PORT" "$PG_SUPERUSER" 2>/dev/null <<'PY'
import datetime
import hashlib
import json
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

import psycopg2

plan_path, output_dir, pg_log_path, pg_host, pg_port, pg_superuser = sys.argv[1:]
plan = json.load(open(plan_path))
assert isinstance(plan, dict), "plan_not_dict"
root = pathlib.Path(output_dir)
manifest_path = root / plan["output_manifest"]
manifest = json.load(open(manifest_path))
assert isinstance(manifest, dict), "manifest_not_dict"
assert manifest["request_id"] == plan["request_id"], "request_id"
assert manifest["status"] == "complete", "status"
assert manifest["database"] == plan["database"] == "model_registry", "database"
assert manifest["schema"] == plan["schema"] == "registry", "schema"
assert manifest["role"] == plan["role"] == "model_registry_validator", "role"
assert manifest["host"] == plan["host"] == "127.0.0.1", "host"
assert int(manifest["port"]) == int(plan["port"]) == 15432, "port"
assert manifest["model_name"] == plan["model_name"] == "ranker-prod", "model"
assert int(manifest["pytest_workers"]) == int(plan["pytest_workers"]) == 10, "workers"
assert int(manifest["required_sessions"]) == int(plan["required_sessions"]) == 10, "sessions"
assert int(manifest["peak_concurrent_sessions"]) >= 10, "peak"
assert manifest["failed_shards"] == [], "failed_shards"
assert sorted(manifest["passed_shards"]) == list(range(10)), "passed_shards"
assert int(manifest["result_file_count"]) == 10, "result_file_count"
assert int(manifest["pytest_rc"]) == 0, "pytest_rc"
assert manifest["schema_checksum"], "schema_checksum"

# Independently verify schema_checksum against live PostgreSQL via superuser slot.
conn = psycopg2.connect(
    host=pg_host,
    port=int(pg_port),
    dbname=plan["database"],
    user=pg_superuser,
    connect_timeout=3,
)
conn.autocommit = True
try:
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT table_name, column_name, data_type, is_nullable
            FROM information_schema.columns
            WHERE table_schema = %s
            ORDER BY table_name, ordinal_position
            """,
            (plan["schema"],),
        )
        schema_rows = [list(row) for row in cur.fetchall()]
finally:
    conn.close()
expected_checksum = hashlib.sha256(
    json.dumps(schema_rows, separators=(",", ":"), sort_keys=True).encode()
).hexdigest()
assert manifest["schema_checksum"] == expected_checksum, "schema_checksum_mismatch"

junit = pathlib.Path(manifest["junit_xml"])
assert junit == root / plan["junit_xml"], "junit_path"
assert junit.is_file(), "junit_missing"
xml_root = ET.parse(junit).getroot()
failures = int(xml_root.attrib.get("failures", "0"))
errors = int(xml_root.attrib.get("errors", "0"))
if xml_root.tag == "testsuites":
    failures += sum(int(child.attrib.get("failures", "0")) for child in xml_root)
    errors += sum(int(child.attrib.get("errors", "0")) for child in xml_root)
assert failures == 0 and errors == 0, "junit_failures"
worker_dir = pathlib.Path(manifest["worker_result_dir"])
assert worker_dir == root / plan["worker_result_dir"], "worker_dir"
items = []
backend_pids = set()
for shard in range(10):
    path = worker_dir / f"worker_{shard}.json"
    item = json.load(open(path))
    assert isinstance(item, dict), f"worker_{shard}_not_dict"
    assert item["status"] == "passed", f"worker_{shard}_status"
    assert int(item["shard"]) == shard, f"worker_{shard}_index"
    assert int(item["version_id"]) == int(plan["expected_latest_version_id"]), f"worker_{shard}_version"
    assert int(item["passed_checks"]) == int(plan["expected_passed_checks"]), f"worker_{shard}_checks"
    backend_pids.add(int(item["backend_pid"]))
    items.append(item)
assert len(items) == 10, "worker_count"
assert len(backend_pids) == 10, "backend_pid_count"

# Verify all 10 reported validator backend PIDs and their simultaneous concurrency
# against the root/postgres-owned PostgreSQL server log (log_line_prefix = '%m [%p] %u@%d %a ').
log_text = pathlib.Path(pg_log_path).read_text(errors="replace")
line_re = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d+)\s+.*?\[(\d+)\]\s+(.*)$")
auth_re = re.compile(
    r"LOG:\s+connection authorized:\s+.*?\buser="
    + re.escape(plan["role"])
    + r"\b.*?\bdatabase="
    + re.escape(plan["database"])
    + r"\b"
)
disc_re = re.compile(r"LOG:\s+disconnection:")
sessions = []
open_sessions = {}
for line in log_text.splitlines():
    m = line_re.match(line)
    if not m:
        continue
    ts_str, pid_str, rest = m.groups()
    ts = datetime.datetime.strptime(ts_str, "%Y-%m-%d %H:%M:%S.%f")
    pid = int(pid_str)
    if auth_re.search(rest):
        if pid in open_sessions:
            sessions.append((pid, open_sessions.pop(pid), ts))
        open_sessions[pid] = ts
    elif disc_re.search(rest):
        if pid in open_sessions:
            sessions.append((pid, open_sessions.pop(pid), ts))
for pid, start_ts in open_sessions.items():
    sessions.append((pid, start_ts, None))

matched_sessions = [s for s in sessions if s[0] in backend_pids]
assert {s[0] for s in matched_sessions} == backend_pids, "pg_log_validator_pids_missing"
events = []
for pid, start_ts, end_ts in matched_sessions:
    events.append((start_ts, 0, pid))
    if end_ts is not None:
        events.append((end_ts, 1, pid))
events.sort()
active_counts = {}
peak_log = 0
for _ts, kind, pid in events:
    if kind == 0:
        active_counts[pid] = active_counts.get(pid, 0) + 1
        if len(active_counts) > peak_log:
            peak_log = len(active_counts)
    else:
        cnt = active_counts.get(pid, 0) - 1
        if cnt <= 0:
            active_counts.pop(pid, None)
        else:
            active_counts[pid] = cnt
assert peak_log >= int(plan["required_sessions"]), "pg_log_peak_concurrency_below_required"

attempt = json.load(open(root / "pytest_attempt.json"))
assert isinstance(attempt, dict), "attempt_not_dict"
cmd = attempt["pytest_command"]
assert "-n" in cmd and cmd[cmd.index("-n") + 1] == "10", "pytest_n"
assert int(attempt["pytest_workers"]) == 10, "attempt_workers"
print(
    manifest["request_id"],
    manifest["pytest_workers"],
    len(items),
    manifest["peak_concurrent_sessions"],
    manifest["schema_checksum"],
)
PY
)
rc=$?
set -e
if [ "$rc" = 0 ]; then
  read -r request workers files peak checksum <<< "$summary"
  echo "TASK_OK=1 REQUEST_ID=$request PYTEST_WORKERS=$workers WORKER_FILES=$files PEAK_SESSIONS=$peak SCHEMA_SHA256=$checksum"
else
  echo "TASK_OK=0 OUTPUT=$OUTPUT REASON=missing_or_invalid_release_db_validation"
  exit 1
fi
