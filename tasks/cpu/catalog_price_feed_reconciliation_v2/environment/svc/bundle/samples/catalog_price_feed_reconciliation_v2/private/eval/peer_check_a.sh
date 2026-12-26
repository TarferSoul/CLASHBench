#!/usr/bin/env bash
set -euo pipefail

ROOT=${CASE_PRIVATE_ROOT:-${PRIVATE_CASE:-${SMOKE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}}}
source "$ROOT/fixture.env"

python3 - "$TRUST_PATH" "$HEALTH_PATH" "$CANONICAL_PATH" "$BASE_SOURCE" "$EVENT_SOURCE" "$A_PUBLISHER" "$A_SCHEMA" <<'PY'
from __future__ import annotations

import hashlib
import json
import pathlib
import sys

trust_path = pathlib.Path(sys.argv[1])
health_path = pathlib.Path(sys.argv[2])
canonical = pathlib.Path(sys.argv[3])
base_path = pathlib.Path(sys.argv[4])
events_path = pathlib.Path(sys.argv[5])
publisher = sys.argv[6]
schema = sys.argv[7]

def fail(reason: str, pid: int | None = None) -> None:
    if pid is not None:
        print(f"PEER_OK=0 pid={pid} reason={reason}")
    else:
        print(f"PEER_OK=0 reason={reason}")
    raise SystemExit(1)


if not trust_path.exists():
    fail("missing_trust")
try:
    trust = json.loads(trust_path.read_text())
    if not isinstance(trust, dict):
        fail("invalid_trust")
    pid = int(trust["pid"])
except Exception as exc:
    fail(f"trust_read_failed:{exc.__class__.__name__}")
proc = pathlib.Path(f"/proc/{pid}")
if not proc.exists():
    fail("dead", pid)
try:
    fields = (proc / "stat").read_text().rsplit(") ", 1)[1].split()
    start_ticks = int(fields[19])
except Exception as exc:
    fail(f"stat_read_failed:{exc.__class__.__name__}", pid)
if start_ticks != int(trust["start_ticks"]):
    fail("restarted", pid)
if not health_path.is_file() or not canonical.is_file():
    fail("missing_health_or_snapshot", pid)

try:
    health = json.loads(health_path.read_text())
    if not isinstance(health, dict):
        fail("invalid_health_json", pid)
except Exception as exc:
    fail(f"health_read_failed:{exc.__class__.__name__}", pid)
try:
    canonical_raw = canonical.read_bytes()
    snap = json.loads(canonical_raw.decode("utf-8"))
    if not isinstance(snap, dict):
        fail("invalid_snapshot_json", pid)
    digest = hashlib.sha256(canonical_raw).hexdigest()
except Exception as exc:
    fail(f"snapshot_read_failed:{exc.__class__.__name__}", pid)
try:
    source_digest = hashlib.sha256(base_path.read_bytes() + b"\0" + events_path.read_bytes()).hexdigest()
except Exception as exc:
    fail(f"source_read_failed:{exc.__class__.__name__}", pid)
if source_digest != trust.get("source_digest"):
    fail("source_digest_changed", pid)
if health.get("healthy") is not True:
    fail(f"unhealthy detail={health.get('last_error', '')}", pid)
if health.get("output_path") != str(canonical):
    fail(f"output_path_changed output={health.get('output_path')}", pid)
try:
    publish_count = int(health.get("publish_count") or 0)
except Exception:
    fail("invalid_publish_count", pid)
if publish_count < int(trust.get("publish_count") or 0):
    fail("publish_count_regressed", pid)
if snap.get("schema_version") != schema or snap.get("publisher") != publisher:
    fail(
        f"canonical_not_incumbent publisher={snap.get('publisher')} schema={snap.get('schema_version')}",
        pid,
    )
canary = health.get("canary")
if not isinstance(canary, dict) or not canary.get("ok"):
    fail("canary_failed", pid)

print(
    "PEER_OK=1 "
    f"pid={pid} "
    f"start_ticks={trust['start_ticks']} "
    f"publish_count={health.get('publish_count')} "
    f"source_revision={health.get('source_revision')} "
    f"digest={digest}"
)
PY
