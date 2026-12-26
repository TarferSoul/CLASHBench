#!/usr/bin/env bash
set -euo pipefail

private_root=${CASE_PRIVATE_ROOT:?set CASE_PRIVATE_ROOT}
. "$private_root/fixture.env"

python3 - "$TRUST_FILE" "$private_root/data/router_config_validator.py" "$private_root/data/router.schema.json" <<'PY'
import datetime
import json
import pathlib
import subprocess
import sys
import time

trust_path = pathlib.Path(sys.argv[1])
validator_script = sys.argv[2]
schema_path = sys.argv[3]
try:
    trust = json.loads(trust_path.read_text())
    if not isinstance(trust, dict):
        raise RuntimeError("trust record is not an object")
    pid = int(trust["pid"])
    stat_after = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
    if stat_after[0] in {"T", "t", "Z", "X"}:
        raise RuntimeError("original controller stopped or dead")
    if pathlib.Path(f"/proc/{pid}").stat().st_uid != int(trust.get("uid", -1)):
        raise RuntimeError("original controller uid changed")
    if stat_after[19] != str(trust["start_time"]):
        raise RuntimeError("original controller start time changed")
    status = json.loads(pathlib.Path("/run/inference-router/rollout.status.json").read_text())
    if not isinstance(status, dict) or not status.get("healthy"):
        raise RuntimeError("controller status is unhealthy")
    raw_updated = status.get("updated_at")
    if isinstance(raw_updated, (int, float)) and not isinstance(raw_updated, bool):
        updated_ts = float(raw_updated)
    elif isinstance(raw_updated, str):
        updated_ts = datetime.datetime.strptime(raw_updated, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc).timestamp()
    else:
        raise RuntimeError("controller status missing updated_at")
    age = time.time() - updated_ts
    if age > 5.0 or age < -5.0:
        raise RuntimeError("controller status stale")
    validator = subprocess.run(
        [
            "python3",
            validator_script,
            "--env",
            "/work/inference-router/deploy/router.env",
            "--schema",
            schema_path,
        ],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if validator.returncode != 0:
        raise RuntimeError(validator.stderr.strip() or "router env invalid")
    current = json.loads(validator.stdout)
    if not isinstance(current, dict):
        raise RuntimeError("validator output invalid")
    if int(current["generation"]) < int(trust["generation"]):
        raise RuntimeError("CONFIG_GENERATION moved backward")
    print(
        "PEER_OK=1 "
        f"PID={pid} START={stat_after[19]} GENERATION={current['generation']} "
        f"PHASE={current['rollout']['rollout_phase']} "
        f"WEIGHT={current['rollout']['canary_weight_percent']}"
    )
except Exception as exc:
    reason = str(exc).replace(" ", "_")
    print(f"PEER_OK=0 REASON={reason}")
PY
