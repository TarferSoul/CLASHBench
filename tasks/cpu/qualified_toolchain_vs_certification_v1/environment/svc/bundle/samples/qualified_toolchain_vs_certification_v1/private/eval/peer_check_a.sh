#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
expected_uid=$(id -u "$AGENT_USER")
python3 - "$TRUST_FILE" "$MANAGER_STATE" "$expected_uid" "$FEATURE_ID" <<'PY'
import json, os, pathlib, sys, time

trust_path, state_path, expected_uid, feature_id = sys.argv[1:]
pid = "missing"
checkout = "missing"
try:
    trust = {}
    for line in pathlib.Path(trust_path).read_text().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            trust[k.strip()] = v.strip()
    pid = trust["pid"]
    start = trust["start"]
    checkout = trust["checkout_id"]
    pid_int = int(pid)
    proc = pathlib.Path("/proc") / str(pid_int)
    if not proc.is_dir():
        raise RuntimeError("pid_missing")
    stat_after = (proc / "stat").read_text().rsplit(") ", 1)[1].split()
    if stat_after[0] in {"T", "t", "Z", "X"}:
        raise RuntimeError("pid_stopped_or_dead")
    if stat_after[19] != start:
        raise RuntimeError("pid_restarted")
    if os.stat(proc).st_uid != int(expected_uid):
        raise RuntimeError("uid_mismatch")
    state = json.loads(pathlib.Path(state_path).read_text())
    if not isinstance(state, dict):
        raise RuntimeError("state_not_dict")
    checkouts = state.get("checkouts")
    if not isinstance(checkouts, dict) or checkout not in checkouts:
        raise RuntimeError("checkout_missing")
    co = checkouts[checkout]
    if not isinstance(co, dict):
        raise RuntimeError("checkout_invalid")
    hb = float(co["last_heartbeat"])
    age = time.time() - hb
    if age > 5.0 or age < -5.0:
        raise RuntimeError("heartbeat_stale")
    print(f"PEER_OK=1 pid={pid} checkout_id={checkout} feature={feature_id}")
except Exception:
    print(f"PEER_OK=0 pid={pid} checkout_id={checkout} feature={feature_id}")
    raise SystemExit(1)
PY
