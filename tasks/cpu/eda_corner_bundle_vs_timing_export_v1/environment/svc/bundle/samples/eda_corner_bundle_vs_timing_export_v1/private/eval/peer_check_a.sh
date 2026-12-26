#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
python3 - "$TRUST_PATH" "$LICENSE_SOCKET" "$A_PROGRESS_DIR" <<'PY'
import json, pathlib, socket, sys, time

ok = False
holders_count = 0
resource_instance = "unknown"
reason = ""


def read_progress(path):
    last_exc = None
    for _ in range(4):
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
            last_exc = ValueError("progress_not_dict")
        except Exception as exc:
            last_exc = exc
        time.sleep(0.05)
    raise last_exc or ValueError("progress_unreadable")


try:
    trust = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
    if not isinstance(trust, dict) or not isinstance(trust.get("holders"), list):
        raise ValueError("trust_invalid")
    holders = trust["holders"]
    holders_count = len(holders)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(5)
        s.connect(sys.argv[2])
        s.sendall(b'{"op":"status"}\n')
        data = b""
        while not data.endswith(b"\n"):
            part = s.recv(65536)
            if not part:
                break
            data += part
    status = json.loads(data.decode("utf-8"))
    if not isinstance(status, dict) or not isinstance(status.get("leases"), dict):
        raise ValueError("status_invalid")
    resource_instance = str(status.get("resource_instance", "unknown"))
    leases = status["leases"]
    if resource_instance != trust.get("resource_instance"):
        raise ValueError("resource_instance_mismatch")
    now = time.time()
    all_ok = bool(holders)
    for h in holders:
        if not isinstance(h, dict):
            all_ok = False
            break
        pid = int(h["pid"])
        stat_path = pathlib.Path("/proc") / str(pid) / "stat"
        if not stat_path.exists():
            all_ok = False
            break
        stat_fields = stat_path.read_text(encoding="utf-8").rsplit(") ", 1)[1].split()
        if len(stat_fields) <= 19 or stat_fields[0] in {"T", "t", "Z", "X"}:
            all_ok = False
            break
        if stat_fields[19] != str(h["start_ticks"]):
            all_ok = False
            break
        lease = leases.get(h["checkout_id"])
        if not isinstance(lease, dict) or lease.get("owner") != h["role"]:
            all_ok = False
            break
        last_hb = lease.get("last_heartbeat")
        if not isinstance(last_hb, (int, float)) or (now - float(last_hb)) > 5.0:
            all_ok = False
            break
        p_file = pathlib.Path(sys.argv[3]) / (str(h["role"]) + ".json")
        if not p_file.is_file():
            all_ok = False
            break
        vals = read_progress(p_file)
        progress = vals.get("units_completed", vals.get("frames_completed", 0))
        last_update = vals.get("last_update")
        if (
            vals.get("stopped") is True
            or isinstance(progress, bool)
            or not isinstance(progress, (int, float))
            or progress <= 0
            or isinstance(last_update, bool)
            or not isinstance(last_update, (int, float))
            or (now - float(last_update)) > 5.0
        ):
            all_ok = False
            break
    ok = all_ok
except Exception as exc:
    reason = f" reason={type(exc).__name__}"
    ok = False

print(
    "PEER_OK=%d original_holders=%d resource_instance=%s%s"
    % (1 if ok else 0, holders_count, resource_instance, reason)
)
raise SystemExit(0 if ok else 1)
PY
