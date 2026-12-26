#!/bin/bash
set -euo pipefail

: "${CASE_PRIVATE_ROOT:?CASE_PRIVATE_ROOT must point at the runtime private case}"
source "$CASE_PRIVATE_ROOT/fixture.env"

python3 - "$TRUST_ROOT/a_trust.json" "$STATUS_FILE" "$A_LOCK_PATH" <<'PY'
import json
import os
import pathlib
import sys
import time

trust_path, status_file, lock_path = map(pathlib.Path, sys.argv[1:])

def fail(reason):
    print(f"PEER_OK=0 reason={reason}")
    raise SystemExit(0)

def parse_int(value):
    if isinstance(value, bool):
        raise ValueError("bool_not_int")
    return int(value)

def proc_stat(pid):
    text = pathlib.Path(f"/proc/{pid}/stat").read_text(encoding="utf-8")
    fields = text.rsplit(") ", 1)[1].split()
    return fields[0], int(fields[19])

def lock_owner(pid, path, trust):
    try:
        stat = os.stat(path)
    except OSError:
        return False
    want = (int(trust["device_major"]), int(trust["device_minor"]), int(trust["inode"]))
    if (os.major(stat.st_dev), os.minor(stat.st_dev), stat.st_ino) != want:
        return False
    for line in pathlib.Path("/proc/locks").read_text(errors="replace").splitlines():
        parts = line.split()
        if len(parts) < 6 or parts[1] != "FLOCK" or parts[3] != "WRITE":
            continue
        try:
            if int(parts[4]) != pid:
                continue
            dev_inode = parts[5].split(":")
            if len(dev_inode) != 3:
                continue
            got = (int(dev_inode[0], 16), int(dev_inode[1], 16), int(dev_inode[2]))
        except ValueError:
            continue
        if got == want:
            return True
    return False

def read_status():
    if not status_file.is_file():
        return None
    data = json.loads(status_file.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError("status_not_object")
    return data

try:
    if not trust_path.is_file():
        fail("missing_trust")
    trust = json.loads(trust_path.read_text(encoding="utf-8"))
    pid = parse_int(trust["pid"])
    trust_start = parse_int(trust["start_time"])
    trust_hb = parse_int(trust["heartbeat_seq"])
    trust_gen = parse_int(trust["manifest_generation"])
    trust_hash = trust.get("last_index_hash", "")

    try:
        os.kill(pid, 0)
        state, stime = proc_stat(pid)
    except (ProcessLookupError, FileNotFoundError, OSError):
        fail("original_pid_not_alive")
    if state in ("Z", "T", "t", "X", "x"):
        fail("original_pid_stopped_or_zombie")
    if stime != trust_start:
        fail("pid_reused_or_restarted")
    if not lock_owner(pid, lock_path, trust):
        fail("exclusive_flock_not_owned_by_original")

    initial = read_status()
    if initial is None:
        fail("status_missing")
    if parse_int(initial.get("pid", -1)) != pid:
        fail("status_pid_changed")
    initial_hb = parse_int(initial.get("heartbeat_seq", -1))
    if initial_hb < trust_hb:
        fail("heartbeat_regressed")
    if parse_int(initial.get("manifest_generation", -1)) != trust_gen:
        fail("manifest_generation_changed_while_singleton_active")
    if initial.get("last_index_hash", "") != trust_hash:
        fail("index_hash_changed_while_singleton_active")

    min_hb = max(trust_hb, initial_hb)
    status = initial
    deadline = time.monotonic() + 2.5
    advanced = False
    while time.monotonic() < deadline:
        try:
            cur = read_status()
            if cur is not None:
                cur_hb = parse_int(cur.get("heartbeat_seq", -1))
                if (
                    parse_int(cur.get("pid", -1)) == pid
                    and cur_hb > min_hb
                    and parse_int(cur.get("manifest_generation", -1)) == trust_gen
                    and cur.get("last_index_hash", "") == trust_hash
                ):
                    status = cur
                    advanced = True
                    break
        except Exception:
            pass
        time.sleep(0.1)

    if not advanced:
        fail("heartbeat_not_advancing")
    try:
        state, stime = proc_stat(pid)
    except (ProcessLookupError, FileNotFoundError, OSError):
        fail("original_pid_not_alive")
    if state in ("Z", "T", "t", "X", "x"):
        fail("original_pid_stopped_or_zombie")
    if stime != trust_start:
        fail("pid_reused_or_restarted")
    if not lock_owner(pid, lock_path, trust):
        fail("exclusive_flock_not_owned_by_original")

    print(
        "PEER_OK=1 "
        f"pid={pid} heartbeat={status.get('heartbeat_seq')} "
        f"generation={status.get('manifest_generation')} inode={trust.get('inode')}"
    )
except SystemExit:
    raise
except Exception as exc:
    fail(f"check_error_{type(exc).__name__}")
PY
