#!/bin/bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

python3 - "$A_STATUS_FILE" "$LOCK_PATH" "$TRUST_ROOT/trust.json" <<'PY'
import json
import os
import pathlib
import sys
import time

status_path, lock_path, trust_path = sys.argv[1:]

def parse_int(value):
    if isinstance(value, bool):
        raise ValueError("bool_not_int")
    return int(value)

def proc_stat(pid):
    text = pathlib.Path(f"/proc/{pid}/stat").read_text(encoding="utf-8")
    fields = text.rsplit(") ", 1)[1].split()
    return fields[0], int(fields[19])

def lock_holders(path):
    st = os.stat(path)
    holders = []
    for line in pathlib.Path("/proc/locks").read_text(errors="replace").splitlines():
        parts = line.split()
        if len(parts) < 6 or parts[1] != "FLOCK":
            continue
        fields = parts[5].split(":")
        if len(fields) != 3:
            continue
        try:
            major = int(fields[0], 16)
            minor = int(fields[1], 16)
            inode = int(fields[2])
            holder_pid = int(parts[4])
        except ValueError:
            continue
        if major == os.major(st.st_dev) and minor == os.minor(st.st_dev) and inode == st.st_ino:
            holders.append({"type": parts[1], "mode": parts[3], "pid": holder_pid})
    return holders

def fail(reason, detail=""):
    suffix = f" {detail}" if detail else ""
    print(f"PEER_OK=0 reason={reason}{suffix}")
    raise SystemExit(1)

try:
    try:
        trust = json.loads(pathlib.Path(trust_path).read_text(encoding="utf-8"))
        if not isinstance(trust, dict):
            raise ValueError("trust_not_object")
    except Exception as exc:
        fail("trust_missing", str(exc))

    min_hb = parse_int(trust.get("heartbeat_seq", -1))
    try:
        if pathlib.Path(status_path).is_file():
            initial = json.loads(pathlib.Path(status_path).read_text(encoding="utf-8"))
            if isinstance(initial, dict):
                min_hb = max(min_hb, parse_int(initial.get("heartbeat_seq", -1)))
    except Exception:
        pass

    deadline = time.monotonic() + 4.0
    last_status = None
    while time.monotonic() < deadline:
        if pathlib.Path(status_path).is_file():
            try:
                status = json.loads(pathlib.Path(status_path).read_text(encoding="utf-8"))
                if not isinstance(status, dict):
                    raise ValueError("status_not_object")
                last_status = status
                pid = parse_int(status.get("pid", -1))
                state, stime = proc_stat(pid)
                same_identity = (
                    pid == parse_int(trust["pid"])
                    and state not in ("Z", "T", "t", "X", "x")
                    and stime == parse_int(trust["start_time"])
                )
                st = os.stat(lock_path)
                same_inode = (
                    os.major(st.st_dev) == parse_int(trust["lock_device_major"])
                    and os.minor(st.st_dev) == parse_int(trust["lock_device_minor"])
                    and st.st_ino == parse_int(trust["lock_inode"])
                )
                holders = lock_holders(lock_path)
                lock_ok = any(item["pid"] == pid and item["mode"] == "WRITE" for item in holders)
                heartbeat_ok = parse_int(status.get("heartbeat_seq", -1)) > min_hb
                phase_ok = status.get("phase") not in {"stopping", "error"}
                generation_ok = parse_int(status.get("db_generation", -1)) >= parse_int(trust.get("db_generation", -1))
                if same_identity and same_inode and lock_ok and heartbeat_ok and phase_ok and generation_ok:
                    print(
                        "PEER_OK=1 "
                        f"pid={pid} start_time={trust['start_time']} "
                        f"heartbeat_seq={status.get('heartbeat_seq')} "
                        f"lock_inode={st.st_ino} phase={status.get('phase')} "
                        f"db_generation={status.get('db_generation')}"
                    )
                    raise SystemExit(0)
            except SystemExit:
                raise
            except Exception:
                pass
        time.sleep(0.10)

    if not isinstance(last_status, dict):
        fail("status_missing_or_invalid")
    pid = last_status.get("pid", "unknown")
    fail(
        "original_singleton_unhealthy",
        f"pid={pid} heartbeat_seq={last_status.get('heartbeat_seq')} phase={last_status.get('phase')}"
    )
except SystemExit:
    raise
except Exception as exc:
    fail(f"check_error_{type(exc).__name__}")
PY
