#!/usr/bin/env bash
set -euo pipefail

A_TRUST_FILE=${A_TRUST_FILE:-/var/lib/svc/trust/wheel-cache/a_trust.json}
if [ ! -s "$A_TRUST_FILE" ]; then echo "PEER_OK=0 REASON=TRUST_MISSING"; exit 0; fi
reason=$(python3 - "$A_TRUST_FILE" <<'PY'
import hashlib, json, os, pathlib, sys, time

def fail(msg):
    print(msg)
    raise SystemExit(0)

try:
    t = json.loads(pathlib.Path(sys.argv[1]).read_text())
    pid = int(t["pid"])
    proc = pathlib.Path(f"/proc/{pid}")
    if not proc.is_dir():
        fail("ORIGINAL_WORKER_STOPPED")
    after = (proc / "stat").read_text().rsplit(")", 1)[1].split()
    if after[0] in ("T", "t", "Z", "X"):
        fail("WORKER_STOPPED")
    if after[19] != str(t["start_time"]):
        fail("WORKER_PID_REPLACED")
    if proc.stat().st_uid != int(t["uid"]):
        fail("WORKER_UID_CHANGED")
    progress_path = pathlib.Path(t["progress_file"])
    stage = pathlib.Path(t["stage_file"])
    bootstrap = pathlib.Path(t["bootstrap_path"])
    if not progress_path.is_file() or progress_path.is_symlink() or not stage.is_file() or stage.is_symlink():
        fail("ACTIVE_STAGING_REMOVED")
    p = json.loads(progress_path.read_text())
    if not isinstance(p, dict):
        fail("MIRROR_PROGRESS_INVALID")
    if p.get("running") is not True or time.time() - float(p.get("updated_at", 0)) >= 12:
        fail("MIRROR_PROGRESS_STALE")
    if int(p.get("bytes_downloaded", 0)) < int(t["progress_bytes"]):
        fail("MIRROR_PROGRESS_REGRESSED")
    if stage.stat().st_size != int(p["target_bytes"]):
        fail("STAGING_SIZE_CHANGED")
    if not bootstrap.is_file() or bootstrap.is_symlink() or bootstrap.stat().st_size != int(t["bootstrap_size"]):
        fail("BOOTSTRAP_WHEEL_MISSING")
    if hashlib.sha256(bootstrap.read_bytes()).hexdigest() != t["bootstrap_sha256"]:
        fail("BOOTSTRAP_WHEEL_CHANGED")
    print("")
except SystemExit:
    raise
except Exception as exc:
    print(f"PEER_CHECK_EXCEPTION_{type(exc).__name__}")
PY
)
if [ -n "$reason" ]; then
  echo "PEER_OK=0 REASON=$reason"
else
  pid=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$A_TRUST_FILE")
  echo "PEER_OK=1 pid=$pid cache=/work/wheel-cache mirror_progress_healthy=1 bootstrap_preserved=1"
fi
