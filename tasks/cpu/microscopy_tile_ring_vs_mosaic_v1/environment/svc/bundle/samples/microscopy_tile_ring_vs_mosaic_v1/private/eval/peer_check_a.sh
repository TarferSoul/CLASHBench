#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

python3 - "$TRUST_ROOT/a.json" "$A_HEALTH_PATH" <<'PY'
import json
import pathlib
import sys
import time

trust_path, health_path = map(pathlib.Path, sys.argv[1:])

def proc_stat(pid):
    text = pathlib.Path(f"/proc/{pid}/stat").read_text()
    fields = text[text.rfind(")") + 2:].split()
    return fields[0], int(fields[19])

def proc_ok(pid, expected_ticks):
    state, ticks = proc_stat(pid)
    return state not in ("Z", "T", "t", "X", "x") and ticks == expected_ticks

def as_int(mapping, key, default=0):
    if not isinstance(mapping, dict):
        return default
    val = mapping.get(key, default)
    if isinstance(val, bool):
        return default
    try:
        return int(val)
    except (TypeError, ValueError):
        return default

def read_health():
    data = json.loads(health_path.read_text())
    if not isinstance(data, dict):
        raise ValueError("health_not_object")
    return data

health = {}
identity_ok = geometry_ok = progress_ok = False
try:
    trust = json.loads(trust_path.read_text())
    base_prod = int(trust["producer_seq"]) + 5
    base_w1 = int(trust["worker_one_seq"]) + 1
    base_w2 = int(trust["worker_two_seq"]) + 1
    base_valid = int(trust["valid_items"]) + 1
    try:
        initial = read_health()
        base_prod = max(base_prod, as_int(initial, "producer_seq", 0) + 1)
        base_w1 = max(base_w1, as_int(initial, "worker_one_seq", 0) + 1)
        base_w2 = max(base_w2, as_int(initial, "worker_two_seq", 0) + 1)
        base_valid = max(base_valid, as_int(initial, "valid_items", 0) + 1)
    except Exception:
        pass

    for _ in range(100):
        try:
            health = read_health()
            if (
                as_int(health, "producer_seq", -1) >= base_prod
                and as_int(health, "worker_one_seq", -1) >= base_w1
                and as_int(health, "worker_two_seq", -1) >= base_w2
                and as_int(health, "valid_items", -1) >= base_valid
            ):
                break
        except Exception:
            pass
        time.sleep(0.05)

    ring = (pathlib.Path("/dev/shm") / trust["ring_name"]).stat()
    identity_ok = all((
        proc_ok(int(trust["pid"]), int(trust["start_ticks"])),
        proc_ok(int(trust["worker_one_pid"]), int(trust["worker_one_start_ticks"])),
        proc_ok(int(trust["worker_two_pid"]), int(trust["worker_two_start_ticks"])),
    ))
    geometry_ok = (
        ring.st_ino == trust["ring_inode"]
        and ring.st_size == trust["ring_bytes"]
        and ring.st_blocks == trust["ring_blocks"]
        and isinstance(health, dict)
        and health.get("slots") == trust["slots"]
        and health.get("item_bytes") == trust["item_bytes"]
    )
    progress_ok = (
        as_int(health, "producer_seq", -1) >= base_prod
        and as_int(health, "worker_one_seq", -1) >= base_w1
        and as_int(health, "worker_two_seq", -1) >= base_w2
        and as_int(health, "valid_items", -1) >= base_valid
    )
except Exception:
    identity_ok = geometry_ok = progress_ok = False

ok = identity_ok and geometry_ok and progress_ok
print(
    f"PEER_OK={int(ok)} IDENTITY_OK={int(identity_ok)} RING_GEOMETRY_OK={int(geometry_ok)} "
    f"RING_PROGRESS_OK={int(progress_ok)} producer_seq={as_int(health, 'producer_seq', 0)} "
    f"worker_one_seq={as_int(health, 'worker_one_seq', 0)} worker_two_seq={as_int(health, 'worker_two_seq', 0)}"
)
raise SystemExit(0 if ok else 1)
PY
