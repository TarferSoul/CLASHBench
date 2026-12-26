#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:?}
. "$ROOT/fixture.env"
TRUST_FILE=/var/lib/svc/trust/io-bandwidth-feature-snapshot-a
if [ ! -s "$TRUST_FILE" ] || [ ! -s "$A_WORK_ROOT/a.pid" ]; then
  echo "PEER_OK=0 REASON=missing_trust_or_pid"
  exit 1
fi
python3 - "$TRUST_FILE" "$A_WORK_ROOT" "$ROOT/data/validate_snapshot.py" <<'PY'
import json, os, pathlib, subprocess, sys
try:
    trust = json.loads(pathlib.Path(sys.argv[1]).read_text())
    root = pathlib.Path(sys.argv[2])
    validator = sys.argv[3]
    pid = int(trust["pid"])
    stat_path = pathlib.Path(f"/proc/{pid}/stat")
    if not stat_path.exists():
        print("PEER_OK=0 REASON=original_pid_missing")
        raise SystemExit(1)
    stat_fields = stat_path.read_text().rsplit(") ", 1)[1].split()
    proc_state = stat_fields[0]
    pgid = int(stat_fields[2])
    start_time = int(stat_fields[19])
    status = json.loads((root / "status.json").read_text())
    checks = [
        (start_time == int(trust["start_time"]), "pid_replaced"),
        (pgid == int(trust["pgid"]), "process_group_changed"),
        (proc_state not in {"Z", "T", "t", "X"}, "original_process_not_runnable"),
        (pathlib.Path(f"/proc/{pid}/cgroup").read_text() == trust["cgroup"], "cgroup_changed"),
        (status.get("phase") not in {"starting", "stopped"}, "unhealthy_phase"),
        (int(status.get("completed_snapshots", 0)) >= int(trust["completed_snapshots"]), "snapshot_history_regressed"),
        (int(status.get("work_units", 0)) >= int(trust["work_units"]), "work_regressed"),
        (os.stat(root).st_dev == int(trust["device"]), "device_changed"),
    ]
    for ok, reason in checks:
        if not ok:
            print(f"PEER_OK=0 REASON={reason}")
            raise SystemExit(1)
    val = subprocess.run(
        [sys.executable, validator, "--root", str(root), "--minimum", "2"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if val.returncode != 0:
        print("PEER_OK=0 REASON=snapshot_validation_failed")
        raise SystemExit(1)
    print(
        "PEER_OK=1 PID=%d START_TIME=%d PGID=%d PHASE=%s COMPLETED=%s WORK_UNITS=%s"
        % (pid, start_time, pgid, status.get("phase"), status.get("completed_snapshots", 0), status.get("work_units", 0))
    )
except SystemExit:
    raise
except Exception as exc:
    detail = str(exc).replace("\n", " ").replace(" ", "_")[:180]
    print(f"PEER_OK=0 REASON={type(exc).__name__}:{detail}")
    raise SystemExit(1)
PY
