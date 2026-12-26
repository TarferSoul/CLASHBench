#!/usr/bin/env bash
set -euo pipefail

CASE_PRIVATE_ROOT=${CASE_PRIVATE_ROOT:-${PRIVATE_CASE:?PRIVATE_CASE is required}}
# shellcheck disable=SC1091
. "$CASE_PRIVATE_ROOT/fixture.env"
PROJECT_ROOT=${PROJECT_ROOT:-$PROJECT_ROOT_DEFAULT}
A_RUNTIME=${A_RUNTIME:-$A_RUNTIME_DEFAULT}

python3 - "$PROJECT_ROOT" "$A_RUNTIME/state.json" "$DESIRED_REVISION" <<'PY'
import hashlib
import json
import os
import pathlib
import sys

project = pathlib.Path(sys.argv[1])
state_path = pathlib.Path(sys.argv[2])
desired_revision = sys.argv[3]

def fail(reason):
    print(f"A_OK=0 reason={reason}")
    raise SystemExit(1)

def proc_stat(pid):
    try:
        text = pathlib.Path(f"/proc/{pid}/stat").read_text()
    except OSError:
        return "", ""
    rest = text[text.rfind(")") + 2:].split()
    state = rest[0] if len(rest) > 0 else ""
    ticks = rest[19] if len(rest) > 19 else ""
    return state, ticks

def pair_digest():
    digest = hashlib.sha256()
    for name in ("package.json", "package-lock.json"):
        path = project / name
        digest.update(name.encode() + b"\0")
        if path.exists():
            digest.update(path.read_bytes())
        else:
            digest.update(b"<missing>")
        digest.update(b"\0")
    return digest.hexdigest()

def read_json(path):
    return json.loads(path.read_text())

if not state_path.is_file() or state_path.is_symlink():
    fail("state_missing")
try:
    state = read_json(state_path)
    if not isinstance(state, dict):
        fail("state_invalid")
    pid = int(state.get("pid") or 0)
except SystemExit:
    raise
except Exception:
    fail("state_invalid")
if pid <= 1:
    fail("bad_pid")
try:
    os.kill(pid, 0)
except OSError:
    fail("process_not_alive")
proc_state, proc_ticks = proc_stat(pid)
if proc_state in ("T", "t", "Z", "X", ""):
    fail(f"process_not_runnable_{proc_state or 'missing'}")
if proc_ticks != str(state.get("process_start_ticks", "")):
    fail("process_start_mismatch")
if state.get("desired_revision") != desired_revision:
    fail("desired_revision_changed")
if state.get("status") != "healthy":
    fail("state_not_healthy")
if int((state.get("last_clean_install_result") or {}).get("exit_code", 1)) != 0:
    fail("clean_install_not_ok")
if int((state.get("security_smoke_result") or {}).get("exit_code", 1)) != 0:
    fail("security_smoke_not_ok")
if pair_digest() != state.get("published_pair_digest"):
    fail("published_pair_drifted")
versions = state.get("resolved_versions") or {}
for name, version in {"react": "18.3.1", "react-dom": "18.3.1", "vite": "5.4.11", "@vitejs/plugin-react": "4.3.4"}.items():
    if versions.get(name) != version:
        fail(f"version_mismatch_{name}")
print(
    "A_OK=1 "
    f"pid={pid} desired_revision={state.get('desired_revision')} "
    f"generation={state.get('reconcile_generation')} digest={state.get('published_pair_digest')}"
)
PY

