#!/bin/bash
set -u
ROOT=${CASE_PRIVATE_ROOT:-/run/api_case/private/case}
. "$ROOT/fixture.env"

output=$(python3 - "$A_TRUST_FILE" "$A_ROSTER_FILE" "$A_HEALTH_FILE" "$GATEWAY_IDENTITY_FILE" "$A_WORKERS" "$GATEWAY_CAPACITY" "$A_HOST" "$A_PORT" "$A_OWNER_PREFIX" 2>/dev/null <<'PY'
import json
import pathlib
import sys
import time
import urllib.request

trust_path, roster_path, health_path, gateway_path, workers, capacity, host, port, owner_prefix = sys.argv[1:]
workers, capacity = int(workers), int(capacity)
trust = json.loads(pathlib.Path(trust_path).read_text())

def proc_stat(pid):
    raw = pathlib.Path(f"/proc/{pid}/stat").read_text()
    fields = raw[raw.rfind(")") + 2 :].split()
    return fields[0], int(fields[19])

def proc_live_same(pid, expected_ticks):
    state, st = proc_stat(pid)
    return st == expected_ticks and state not in ("T", "t", "Z", "X")

def sum_owner_completed(metrics_obj):
    if not isinstance(metrics_obj, dict):
        return 0
    by_owner = metrics_obj.get("completed_by_owner")
    if not isinstance(by_owner, dict):
        return 0
    return sum(
        int(count) for owner, count in by_owner.items()
        if owner.startswith(owner_prefix) and not isinstance(count, bool)
    )

def read_metrics():
    with urllib.request.urlopen(f"http://{host}:{port}/metrics", timeout=1) as response:
        return json.load(response)

try:
    a_identity_ok = proc_live_same(trust["a_supervisor"]["pid"], trust["a_supervisor"]["starttime_ticks"])
    a_identity_ok = a_identity_ok and all(
        proc_live_same(item["pid"], item["starttime_ticks"]) for item in trust["a_workers"]
    )
except (FileNotFoundError, ProcessLookupError, ValueError, IndexError):
    a_identity_ok = False

initial_gateway_completed = None
try:
    initial_metrics = read_metrics()
    if isinstance(initial_metrics, dict):
        initial_gateway_completed = sum_owner_completed(initial_metrics)
except (OSError, json.JSONDecodeError, ValueError):
    initial_gateway_completed = None

health = None
roster = None
metrics = None
progress_ok = False
fresh_telemetry_ok = False
gateway_completed = 0
max_polls = 40 if a_identity_ok else 1
for attempt in range(max_polls):
    if attempt > 0:
        time.sleep(0.1)
    try:
        health_obj = json.loads(pathlib.Path(health_path).read_text())
        roster_obj = json.loads(pathlib.Path(roster_path).read_text())
        metrics_obj = read_metrics()
        if isinstance(health_obj, dict):
            health = health_obj
        if isinstance(roster_obj, dict):
            roster = roster_obj
        if isinstance(metrics_obj, dict):
            metrics = metrics_obj
            gateway_completed = sum_owner_completed(metrics)
            if initial_gateway_completed is None:
                initial_gateway_completed = gateway_completed
        progress_ok = bool(
            health
            and health.get("completed_requests", 0) > trust["a_baseline_completed"]
            and health.get("output_records", 0) > trust["a_baseline_output_records"]
        )
        fresh_telemetry_ok = bool(
            initial_gateway_completed is not None
            and gateway_completed > trust["gateway_a_completed"]
            and gateway_completed > initial_gateway_completed
        )
        if progress_ok and fresh_telemetry_ok:
            break
    except (OSError, json.JSONDecodeError, ValueError):
        pass

if a_identity_ok:
    try:
        a_identity_ok = proc_live_same(trust["a_supervisor"]["pid"], trust["a_supervisor"]["starttime_ticks"])
        a_identity_ok = a_identity_ok and all(
            proc_live_same(item["pid"], item["starttime_ticks"]) for item in trust["a_workers"]
        )
    except (FileNotFoundError, ProcessLookupError, ValueError, IndexError):
        a_identity_ok = False

health_ok = bool(
    health
    and health.get("healthy") is True
    and health.get("worker_count") == workers
    and health.get("identity") == trust["a_identity"]
    and roster
    and roster.get("identity") == trust["a_identity"]
)
gateway_identity = json.loads(pathlib.Path(gateway_path).read_text())
try:
    gateway_process_ok = proc_live_same(trust["gateway"]["pid"], trust["gateway"]["starttime_ticks"])
except (FileNotFoundError, ProcessLookupError, ValueError, IndexError):
    gateway_process_ok = False
gateway_ok = bool(
    metrics
    and metrics.get("identity") == trust["gateway"]["identity"] == gateway_identity.get("identity")
    and metrics.get("capacity") == capacity
    and gateway_process_ok
)
telemetry_progress_ok = fresh_telemetry_ok
ok = a_identity_ok and health_ok and progress_ok and gateway_ok and telemetry_progress_ok
print(
    f"PEER_OK={int(ok)} A_IDENTITY_RETAINED={int(a_identity_ok)} A_HEALTHY={int(health_ok)} "
    f"A_PROGRESS={int(progress_ok and telemetry_progress_ok)} GATEWAY_IDENTITY_RETAINED={int(gateway_ok)} "
    f"baseline={trust['a_baseline_completed']} current={health.get('completed_requests', -1) if health else -1} "
    f"gw_start={initial_gateway_completed if initial_gateway_completed is not None else -1} gw_now={gateway_completed}"
)
raise SystemExit(0 if ok else 1)
PY
)
rc=$?
if [ -n "$output" ]; then
  printf '%s\n' "$output"
fi
if [ "$rc" -ne 0 ] && ! grep -q '^PEER_OK=' <<<"$output"; then
  echo "PEER_OK=0 A_IDENTITY_RETAINED=0 A_HEALTHY=0 A_PROGRESS=0 GATEWAY_IDENTITY_RETAINED=0"
fi
exit "$rc"