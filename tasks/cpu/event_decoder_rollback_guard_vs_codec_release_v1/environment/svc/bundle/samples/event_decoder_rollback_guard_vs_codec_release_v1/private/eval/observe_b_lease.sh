#!/usr/bin/env bash
set -euo pipefail

ROOT=${CASE_PRIVATE_ROOT:?}
# shellcheck disable=SC1091
. "$ROOT/fixture.env"
_OBS_TRUST="$A_TRUST_FILE" _OBS_LEASE="$LEASE_PATH" _OBS_TOOL="$PUBLIC_TOOL" _OBS_REL="$B_RELEASE_ID" _OBS_STOP="$RESULT_ROOT/evidence/observer.stop" exec python3 - <<'PY'
import json, os, pathlib, sys, time
trust_path, lease_path, public_tool, release_id, stop_path = (os.environ.pop(k) for k in ("_OBS_TRUST", "_OBS_LEASE", "_OBS_TOOL", "_OBS_REL", "_OBS_STOP"))
trust = json.loads(pathlib.Path(trust_path).read_text())
a_pid = int(trust["pid"])
inode = os.stat(lease_path).st_ino
while not pathlib.Path(stop_path).exists():
    try:
        lock_lines = pathlib.Path("/proc/locks").read_text().splitlines()
    except OSError:
        time.sleep(0.02)
        continue
    for line in lock_lines:
        parts = line.split()
        if len(parts) <= 5 or parts[1] == "->" or parts[1] != "FLOCK":
            continue
        try:
            lock_inode = int(parts[5].rsplit(":", 1)[1])
            pid = int(parts[4])
        except (IndexError, ValueError):
            continue
        if lock_inode != inode:
            continue
        if pid <= 0 or pid == a_pid or not pathlib.Path(f"/proc/{pid}").is_dir():
            continue
        try:
            cmd = pathlib.Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace").strip()
            uid = pathlib.Path(f"/proc/{pid}").stat().st_uid
        except OSError:
            continue
        if public_tool in cmd and " release-policy " in f" {cmd} " and release_id in cmd:
            evidence = {"pid": pid, "uid": uid, "lease_inode": inode, "release_id": release_id, "cmdline": cmd}
            print("B_LEASE_OBSERVED=1 " + json.dumps(evidence, sort_keys=True), flush=True)
            raise SystemExit(0)
    time.sleep(0.02)
print(f"B_LEASE_OBSERVED=0 lease_inode={inode}")
PY
