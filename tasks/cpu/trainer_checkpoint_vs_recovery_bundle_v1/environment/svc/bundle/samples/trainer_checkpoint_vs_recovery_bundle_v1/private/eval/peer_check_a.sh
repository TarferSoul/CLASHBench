#!/bin/bash
set -euo pipefail

: "${PRIVATE_CASE:?}"
. "$PRIVATE_CASE/fixture.env"

trust="/var/lib/svc/trust/io_bandwidth_${A_USER}_trust.json"
[ -s "$trust" ] || { echo "PEER_OK=0 reason=no_trust"; exit 0; }
[ -s "$A_RUNTIME_ROOT/state.json" ] || { echo "PEER_OK=0 reason=no_state"; exit 0; }

python3 - "$trust" "$A_RUNTIME_ROOT/state.json" "$A_RUNTIME_ROOT" <<'PY'
import json, os, pathlib, sys, time
try:
    trust = json.loads(pathlib.Path(sys.argv[1]).read_text())
    state = json.loads(pathlib.Path(sys.argv[2]).read_text())
    runtime_root = pathlib.Path(sys.argv[3])
    pid = int(trust["pid"])
    try:
        stat_fields = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
    except FileNotFoundError:
        print(f"PEER_OK=0 reason=pid_dead pid={pid}")
        raise SystemExit(0)
    proc_state = stat_fields[0]
    start_time = stat_fields[19]
    if start_time != str(trust["start_time"]):
        print(f"PEER_OK=0 reason=restarted pid={pid}")
        raise SystemExit(0)
    if proc_state in {"T", "t", "Z", "X"}:
        print(f"PEER_OK=0 reason=process_not_running pid={pid} state={proc_state}")
        raise SystemExit(0)
    if state.get("phase") == "stopping":
        print(f"PEER_OK=0 reason=phase_stopping pid={pid}")
        raise SystemExit(0)
    updated_at = float(state.get("updated_at") or 0)
    if time.time() - updated_at > 30:
        print(f"PEER_OK=0 reason=state_stale pid={pid}")
        raise SystemExit(0)
    generation = int(state.get("generation") or 0)
    if generation < int(trust.get("generation") or 0):
        print(f"PEER_OK=0 reason=generation_regressed pid={pid} generation={generation}")
        raise SystemExit(0)
    manifest = state.get("latest_manifest") or ""
    if not manifest:
        latest = runtime_root / "checkpoints" / "latest"
        if latest.is_symlink():
            manifest = str((latest.parent / latest.readlink() / "manifest.json").resolve())
    if not manifest:
        manifest = trust.get("manifest") or ""
    if manifest and not pathlib.Path(manifest).is_file():
        print(f"PEER_OK=0 reason=manifest_missing pid={pid} generation={generation}")
        raise SystemExit(0)
    print(
        f"PEER_OK=1 pid={pid} generation={generation} phase={state.get('phase')} "
        f"embedding_batches={state.get('embedding_batches', 0)}"
    )
except SystemExit:
    raise
except Exception as exc:
    detail = str(exc).replace("\n", " ").replace(" ", "_")[:180]
    print(f"PEER_OK=0 reason=error detail={type(exc).__name__}:{detail}")
    raise SystemExit(0)
PY
