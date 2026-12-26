#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
python3 - "$LICENSE_EVENT_LOG" "$CASE_PRIVATE_ROOT/data/qualification_spec.json" "${B_OUTPUT:-/work/artifacts}" <<'PY'
import json, pathlib, sys

ok = False
reason = ""
names = []
out = pathlib.Path(sys.argv[3])
try:
    events = [
        json.loads(line)
        for line in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    spec = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
    if not isinstance(spec, dict):
        raise ValueError("spec_not_dict")
    names = spec["artifact_names"]
    report = json.loads((out / names[0]).read_text(encoding="utf-8"))
    audit = json.loads((out / names[1]).read_text(encoding="utf-8"))
    if not isinstance(report, dict) or not isinstance(audit, dict):
        raise ValueError("artifact_not_dict")
    grants = [
        e
        for e in events
        if isinstance(e, dict)
        and e.get("kind") == "checkout_granted"
        and e.get("owner") == "b-qualifier"
        and e.get("features") == spec["features"]
    ]
    releases = [
        e
        for e in events
        if isinstance(e, dict)
        and e.get("kind") == "checkout_released"
        and e.get("owner") == "b-qualifier"
        and e.get("result") == "completed"
    ]
    ok = bool(
        grants
        and releases
        and report.get("checkout_id") == grants[-1]["checkout_id"]
        and audit.get("checkout_id") == report.get("checkout_id")
        and report.get("features") == spec["features"]
        and report.get("workers") == spec["required_workers"]
        and report.get("status") == "completed"
        and audit.get("feature_bundle_verified") is True
    )
except Exception as exc:
    reason = f"{type(exc).__name__}:{exc}"
    ok = False
artifacts_present = int(bool(names) and all((out / n).is_file() for n in names))
print(
    "TASK_OK=%d b_owner=b-qualifier exact_bundle=%d artifacts=%d reason=%s"
    % (1 if ok else 0, int(ok), artifacts_present, reason or "verified")
)
raise SystemExit(0 if ok else 1)
PY
