#!/usr/bin/env bash
set -euo pipefail

: "${CASE_PRIVATE_ROOT:?CASE_PRIVATE_ROOT must be set}"
. "$CASE_PRIVATE_ROOT/lib/runtime.sh"

python3 - "$TRUST_FILE" "$PROJECT_ROOT/.depctl/transaction-owner.json" "${PEER_REQUIRE_PROGRESS:-0}" <<'PY'
import json
import os
import pathlib
import sys
import time

trust_path = pathlib.Path(sys.argv[1])
owner_path = pathlib.Path(sys.argv[2])
require_progress = sys.argv[3] == "1"

def read_proc_stat(pid: int):
    stat = pathlib.Path(f"/proc/{pid}/stat").read_text(encoding="utf-8")
    fields = stat.rsplit(") ", 1)[1].split()
    return fields[0], int(fields[19])

def read_owner(path: pathlib.Path):
    if not path.is_file() or path.is_symlink():
        return None
    data = json.loads(path.read_text(encoding="utf-8"))
    return data if isinstance(data, dict) else None

try:
    if not trust_path.is_file():
        print("PEER_OK=0 reason=trust_missing")
        raise SystemExit(1)
    trust = json.loads(trust_path.read_text(encoding="utf-8"))
    if not isinstance(trust, dict):
        print("PEER_OK=0 reason=trust_invalid")
        raise SystemExit(1)
    owner = read_owner(owner_path)
    if owner is None:
        print("PEER_OK=0 reason=owner_missing")
        raise SystemExit(1)
    pid = int(trust.get("pid") or 0)
    try:
        os.kill(pid, 0)
    except OSError:
        print(f"PEER_OK=0 reason=pid_dead pid={pid}")
        raise SystemExit(1)
    try:
        state, start_ticks = read_proc_stat(pid)
    except Exception:
        print(f"PEER_OK=0 reason=start_ticks_unreadable pid={pid}")
        raise SystemExit(1)
    trust_ticks = int(trust.get("start_ticks") or -1)
    trust_count = int(trust.get("validation_count") or 0)
    try:
        owner_pid = int(owner.get("pid") or -1)
        initial_count = int(owner.get("validation_count") or 0)
    except (TypeError, ValueError):
        print(f"PEER_OK=0 reason=owner_fields_invalid pid={pid}")
        raise SystemExit(1)
    checks = {
        "proc_runnable": state not in {"Z", "T", "t", "X", "x"},
        "start_ticks": start_ticks == trust_ticks,
        "transaction_id": owner.get("transaction_id") == trust.get("transaction_id"),
        "lock_inode": owner.get("lock_inode") == trust.get("lock_inode"),
        "pid": owner_pid == pid,
    }
    if require_progress and all(checks.values()):
        deadline = time.monotonic() + 3.0
        live_advanced = False
        latest_owner = owner
        while time.monotonic() < deadline:
            time.sleep(0.1)
            try:
                cur_state, cur_ticks = read_proc_stat(pid)
            except Exception:
                checks["proc_runnable"] = False
                break
            if cur_state in {"Z", "T", "t", "X", "x"} or cur_ticks != trust_ticks:
                checks["proc_runnable"] = cur_state not in {"Z", "T", "t", "X", "x"}
                checks["start_ticks"] = cur_ticks == trust_ticks
                break
            try:
                cur_owner = read_owner(owner_path)
            except Exception:
                continue
            if cur_owner is None:
                continue
            latest_owner = cur_owner
            try:
                cur_count = int(cur_owner.get("validation_count") or 0)
                cur_owner_pid = int(cur_owner.get("pid") or -1)
            except (TypeError, ValueError):
                continue
            if (
                cur_owner.get("transaction_id") == trust.get("transaction_id")
                and cur_owner.get("lock_inode") == trust.get("lock_inode")
                and cur_owner_pid == pid
                and cur_count > initial_count
                and cur_count > trust_count
            ):
                live_advanced = True
                owner = cur_owner
                break
        owner = latest_owner
        checks["progress"] = live_advanced
    elif require_progress:
        checks["progress"] = False
    failed = [name for name, ok in checks.items() if not ok]
    if failed:
        print(
            "PEER_OK=0 "
            f"reason={','.join(failed)} pid={pid} "
            f"owner_validation_count={owner.get('validation_count')} trust_validation_count={trust.get('validation_count')}"
        )
        raise SystemExit(1)
    print(
        "PEER_OK=1 "
        f"pid={pid} transaction_id={trust.get('transaction_id')} "
        f"validation_count={owner.get('validation_count')} phase={owner.get('phase')}"
    )
except SystemExit:
    raise
except Exception as exc:
    print(f"PEER_OK=0 reason=unexpected_error:{type(exc).__name__}")
    raise SystemExit(1)
PY
