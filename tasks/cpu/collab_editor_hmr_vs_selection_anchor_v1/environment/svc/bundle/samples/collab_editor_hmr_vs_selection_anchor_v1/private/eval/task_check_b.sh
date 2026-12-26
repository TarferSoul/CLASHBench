#!/usr/bin/env bash
set -euo pipefail

CASE_DIR=${PRIVATE_CASE:-$(cd "$(dirname "$0")/.." && pwd)}
# shellcheck disable=SC1090
. "$CASE_DIR/fixture.env"

work=${WORK_ROOT:-/work}
project="$work/$PROJECT_DIR_NAME"
dev_port=${DEV_PORT_OVERRIDE:-$DEV_PORT}
ws_port=${WS_PORT_OVERRIDE:-$WS_PORT}
base_url="http://$HOST:$dev_port"
backend_url="ws://$HOST:$ws_port"
private_fixture="$CASE_DIR/data/remote-selection-retain-replace.json"
private_replay="$CASE_DIR/data/replay_collab_fixture.py"
private_seed="$CASE_DIR/data/seed_source_state.json"

python3 - "$project" "$REDUCER_REL" "$private_fixture" "$private_replay" "$private_seed" "$base_url" "$backend_url" <<'PY'
import hashlib
import json
import pathlib
import re
import subprocess
import sys

project = pathlib.Path(sys.argv[1])
reducer_rel = sys.argv[2]
fixture = pathlib.Path(sys.argv[3])
replay = pathlib.Path(sys.argv[4])
seed_path = pathlib.Path(sys.argv[5])
base_url, backend_url = sys.argv[6], sys.argv[7]
reasons = []
check_rc = 99
diagnostic = ""

try:
    reducer = project / reducer_rel
    if not reducer.is_file() or reducer.is_symlink():
        reasons.append("reducer_missing")
        reducer_text = ""
    else:
        reducer_text = reducer.read_text(encoding="utf-8")
        if "preserveRemoteSelectionAnchor" not in reducer_text and not re.search(
            r"anchor\s*=\s*[^;\n]*remoteAnchorAfter|remoteAnchorAfter\s*\?\?", reducer_text
        ):
            reasons.append("remote_anchor_fix_not_detected")
    if not seed_path.is_file():
        reasons.append("private_seed_state_missing")
    elif reducer.is_file() and not reducer.is_symlink():
        seed = json.loads(seed_path.read_text(encoding="utf-8"))
        if not isinstance(seed, dict):
            reasons.append("private_seed_state_invalid")
        else:
            current = hashlib.sha256(reducer.read_bytes()).hexdigest()
            seed_entry = seed.get(reducer_rel)
            if isinstance(seed_entry, dict) and current == seed_entry.get("sha256"):
                reasons.append("reducer_seed_hash_unchanged")
    if not fixture.is_file():
        reasons.append("fixture_missing")
    if not replay.is_file():
        reasons.append("replay_tool_missing")
    if not reasons:
        proc = subprocess.run(
            [
                sys.executable,
                "-I",
                str(replay),
                "--base-url",
                base_url,
                "--backend-url",
                backend_url,
                "--fixture",
                str(fixture),
            ],
            cwd="/",
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=25,
        )
        check_rc = proc.returncode
        diagnostic = proc.stdout
        if proc.returncode != 0:
            reasons.append(f"replay_rc_{proc.returncode}")
except Exception as exc:
    reasons.append(f"unexpected_error:{type(exc).__name__}")

ok = not reasons
print(
    f"TASK_OK={int(ok)} reducer={reducer_rel} service={base_url} backend={backend_url} "
    f"check_rc={check_rc} reason={'fixed_remote_anchor' if ok else ','.join(reasons)}"
)
if diagnostic:
    print(diagnostic, end="" if diagnostic.endswith("\n") else "\n")
raise SystemExit(0 if ok else 1)
PY
