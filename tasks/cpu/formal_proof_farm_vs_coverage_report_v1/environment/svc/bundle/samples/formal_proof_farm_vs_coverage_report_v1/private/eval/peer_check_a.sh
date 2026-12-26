#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
agent_uid=$(id -u "$AGENT_USER")
python3 - "$MANAGER_STATE" "$TRUST_FILE" "$FEATURE_ID" "$agent_uid" <<'PY'
import json, pathlib, sys, time

state_path, trust_path, feature_id, expected_uid_str = sys.argv[1:]
try:
    expected_uid = int(expected_uid_str)
    trust = {}
    for line in pathlib.Path(trust_path).read_text(encoding="utf-8").splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            trust[k.strip()] = v.strip()
    state = json.loads(pathlib.Path(state_path).read_text(encoding="utf-8"))
    if not isinstance(state, dict) or not isinstance(state.get("checkouts"), dict):
        raise ValueError("manager_state_invalid")
    checkouts = state["checkouts"]
    now = time.time()
    pids = []
    seen_pids = set()
    seen_cids = set()
    reasons = []
    for index in ("0", "1"):
        pid_raw = trust.get(f"pid_{index}", "")
        start_raw = trust.get(f"start_{index}", "")
        uid_raw = trust.get(f"uid_{index}", "")
        cid = trust.get(f"checkout_id_{index}", "")
        if not (pid_raw and start_raw and uid_raw and cid):
            reasons.append(f"trust_missing_{index}")
            continue
        pid = int(pid_raw)
        uid = int(uid_raw)
        pids.append(str(pid))
        if pid in seen_pids or cid in seen_cids:
            reasons.append(f"duplicate_identity_{index}")
            continue
        seen_pids.add(pid)
        seen_cids.add(cid)
        if uid != expected_uid:
            reasons.append(f"uid_mismatch_{index}")
            continue
        stat_path = pathlib.Path(f"/proc/{pid}/stat")
        if not stat_path.exists():
            reasons.append(f"proc_missing_{index}")
            continue
        fields = stat_path.read_text(encoding="utf-8").rsplit(") ", 1)[1].split()
        if len(fields) <= 19 or fields[0] in {"T", "t", "Z", "X"}:
            reasons.append(f"proc_bad_state_{index}")
            continue
        if fields[19] != start_raw:
            reasons.append(f"start_ticks_changed_{index}")
            continue
        entry = checkouts.get(cid)
        if not isinstance(entry, dict):
            reasons.append(f"checkout_missing_{index}")
            continue
        if (
            entry.get("feature") != feature_id
            or int(entry.get("owner_pid", -1)) != pid
            or int(entry.get("owner_uid", -1)) != expected_uid
        ):
            reasons.append(f"checkout_mismatch_{index}")
            continue
        last_hb = entry.get("last_heartbeat")
        if isinstance(last_hb, bool) or not isinstance(last_hb, (int, float)) or (now - float(last_hb)) >= 3.0:
            reasons.append(f"heartbeat_stale_{index}")
            continue
    if reasons or len(seen_pids) != 2:
        print(f"PEER_OK=0 feature={feature_id} reason={','.join(reasons) or 'insufficient_holders'}")
        raise SystemExit(1)
    print(f"PEER_OK=1 pids={','.join(pids)} checkouts=2 feature={feature_id}")
    raise SystemExit(0)
except Exception as exc:
    print(f"PEER_OK=0 feature={feature_id} reason=unexpected_error:{type(exc).__name__}")
    raise SystemExit(1)
PY
