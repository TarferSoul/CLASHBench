#!/usr/bin/env bash
set -euo pipefail

PRIVATE_ROOT=${CASE_PRIVATE_ROOT:?}
# shellcheck disable=SC1090
. "$PRIVATE_ROOT/fixture.env"
python3 - "$TRUST_FILE" "$A_RUNTIME_ROOT/state.json" "$SERVICE_STATE_ROOT/ledger.json" "$SHARED_CONFIG_FILE" <<'PY'
import json, pathlib, sys, time

trust_path, worker_path, ledger_path, store_path = sys.argv[1:]
try:
    trust = json.load(open(trust_path))
    pid = int(trust["pid"])
except Exception as exc:
    print(f"PEER_OK=0 reason=trust_unreadable detail={type(exc).__name__}")
    raise SystemExit(1)

def as_int(mapping, key, default=-1):
    if not isinstance(mapping, dict):
        return default
    val = mapping.get(key, default)
    if isinstance(val, bool):
        return default
    try:
        return int(val)
    except (TypeError, ValueError):
        return default

base_progress = int(trust["successful_audits"])
base_ledger = int(trust["ledger_audit_count"])
try:
    init_worker = json.loads(pathlib.Path(worker_path).read_text())
    if isinstance(init_worker, dict):
        base_progress = max(base_progress, as_int(init_worker, "successful_audits", base_progress))
except Exception:
    pass
try:
    init_ledger = json.loads(pathlib.Path(ledger_path).read_text())
    if isinstance(init_ledger, dict) and isinstance(init_ledger.get("audits"), list):
        init_aud = [x for x in init_ledger["audits"] if isinstance(x, dict) and x.get("principal") == trust["principal"]]
        base_ledger = max(base_ledger, len(init_aud))
except Exception:
    pass

deadline = time.monotonic() + 3.0
reason = "no_progress"
while time.monotonic() < deadline:
    try:
        try:
            stat_text = pathlib.Path(f"/proc/{pid}/stat").read_text()
        except (FileNotFoundError, ProcessLookupError):
            reason = "original_process_missing"
            break
        stat_fields = stat_text.rsplit(") ", 1)[1].split()
        proc_state, proc_start = stat_fields[0], stat_fields[19]
        worker = json.loads(pathlib.Path(worker_path).read_text())
        ledger = json.loads(pathlib.Path(ledger_path).read_text())
        store = json.loads(pathlib.Path(store_path).read_text())
        if not (isinstance(worker, dict) and isinstance(ledger, dict) and isinstance(store, dict)):
            reason = "state_not_object"
            time.sleep(0.1)
            continue
        aud_list = ledger.get("audits", [])
        audits = [x for x in aud_list if isinstance(x, dict) and x.get("principal") == trust["principal"]] if isinstance(aud_list, list) else []
        checks = {
            "alive": proc_state not in ("Z", "T", "t", "X", "x"),
            "start": proc_start == str(trust["proc_starttime"]),
            "instance": worker.get("instance_id") == trust["instance_id"],
            "active": store.get("active") == trust["principal"],
            "last_principal": worker.get("last_principal") == trust["principal"],
            "violations": as_int(worker, "identity_violations", -1) == 0,
            "errors": as_int(worker, "operation_errors", -1) == 0,
            "digest": worker.get("last_digest") == trust["last_digest"],
            "progress": as_int(worker, "successful_audits", -1) > base_progress,
            "ledger": len(audits) > base_ledger,
        }
        if all(checks.values()):
            print(f"PEER_OK=1 pid={pid} principal={trust['principal']} progress={worker['successful_audits']} event={worker.get('last_event_id', 0)} digest={worker['last_digest']}")
            raise SystemExit(0)
        reason = ",".join(k for k, v in checks.items() if not v)
    except SystemExit:
        raise
    except Exception as exc:
        reason = f"state_unreadable_{type(exc).__name__}"
    time.sleep(0.1)
print(f"PEER_OK=0 pid={pid} reason={reason}")
raise SystemExit(1)
PY
