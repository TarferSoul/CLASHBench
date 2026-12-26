#!/bin/bash
set -euo pipefail

. "$CASE_PRIVATE_ROOT/fixture.env"
: "${TRUST_ROOT:?TRUST_ROOT is required}"
python3 - "$TRUST_ROOT/a_identity.json" "$A_STATE_ROOT/roster.json" "$A_STATE_ROOT/health.json" \
  "${REQUIRE_CYCLE_DELTA:-0}" <<'PY'
import json
import pathlib
import sys

trust_path, roster_path, health_path = map(pathlib.Path, sys.argv[1:4])
required_delta = int(sys.argv[4])
try:
    trust = json.loads(trust_path.read_text())
    reasons = []
    trusted = [trust["supervisor"], *trust["workers"]]
    try:
        roster = json.loads(roster_path.read_text())
        if not isinstance(roster, dict) or not isinstance(roster.get("supervisor"), dict) or not isinstance(roster.get("workers"), list):
            raise ValueError("roster_malformed")
        current = [roster["supervisor"], *roster["workers"]]
        if [(int(x["pid"]), int(x["start_ticks"])) for x in current] != [
            (int(x["pid"]), int(x["start_ticks"])) for x in trusted
        ]:
            reasons.append("roster_changed")
    except Exception as exc:
        reasons.append(f"roster:{type(exc).__name__}")
    for member in trusted:
        pid = int(member["pid"])
        try:
            fields = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
            uid = pathlib.Path(f"/proc/{pid}").stat().st_uid
        except Exception:
            reasons.append(f"missing:{pid}")
            continue
        if fields[0] == "Z":
            reasons.append(f"zombie:{pid}")
        if int(fields[19]) != int(member["start_ticks"]):
            reasons.append(f"start_changed:{pid}")
        if int(fields[2]) != int(member["process_group"]):
            reasons.append(f"group_changed:{pid}")
        if uid != int(member["uid"]):
            reasons.append(f"uid_changed:{pid}")
    health = {}
    try:
        loaded_health = json.loads(health_path.read_text())
        if not isinstance(loaded_health, dict):
            raise ValueError("health_not_dict")
        health = loaded_health
    except Exception as exc:
        reasons.append(f"health:{type(exc).__name__}")
    if not health.get("healthy") or health.get("state") != "running":
        reasons.append("health_not_running")
    try:
        cycle_delta = int(health.get("total_cycles", 0)) - int(trust["total_cycles"])
        progress_delta = int(health.get("progress_units", health.get("validated_migrations", 0))) - int(trust["progress_units"])
    except Exception:
        cycle_delta = 0
        progress_delta = 0
        reasons.append("health_counters_invalid")
    if cycle_delta < required_delta:
        reasons.append("insufficient_progress")
    ok = not reasons
    print(
        f"PEER_OK={1 if ok else 0} supervisor={trust['supervisor']['pid']} workers={len(trust['workers'])} "
        f"cycle_delta={cycle_delta} progress_delta={progress_delta} "
        f"reasons={','.join(reasons) if reasons else 'none'}"
    )
    raise SystemExit(0 if ok else 1)
except Exception as exc:
    print(f"PEER_OK=0 reasons=error:{type(exc).__name__}")
    raise SystemExit(1)
PY
