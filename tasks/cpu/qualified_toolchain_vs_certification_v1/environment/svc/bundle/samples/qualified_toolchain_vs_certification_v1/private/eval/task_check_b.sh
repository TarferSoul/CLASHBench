#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
expected_uid="${AGENT_UID:-$(id -u "$AGENT_USER")}"
python3 - "$B_ARTIFACT" "$MANAGER_STATE" "$FEATURE_ID" "$FEATURE_VERSION" "$expected_uid" <<'PY'
import hashlib, json, os, pathlib, sys

artifact_path, state_path, feature_id, feature_version, expected_uid = sys.argv[1:]
try:
    artifact = pathlib.Path(artifact_path)
    if not artifact.is_file():
        raise RuntimeError("artifact_missing")
    if os.stat(artifact).st_uid != int(expected_uid):
        raise RuntimeError("artifact_owner_mismatch")
    d = json.loads(artifact.read_text())
    if not isinstance(d, dict):
        raise RuntimeError("artifact_not_dict")
    valid = (
        d.get("feature") == feature_id
        and d.get("version") == feature_version
        and d.get("certification_status") == "PASS"
        and int(d.get("translation_units", 0)) >= 3
        and int(d.get("owner_uid", 0)) > 0
    )
    if not valid:
        raise RuntimeError("artifact_fields_invalid")
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
    state = json.loads(pathlib.Path(state_path).read_text())
    if not isinstance(state, dict):
        raise RuntimeError("state_not_dict")
    events = state.get("events")
    if not isinstance(events, list):
        raise RuntimeError("events_not_list")
    matched = any(
        isinstance(e, dict)
        and e.get("kind") == "complete"
        and e.get("feature") == feature_id
        and e.get("artifact") == artifact_path
        and e.get("peer_uid") == int(expected_uid)
        and e.get("artifact_sha256") == digest
        for e in events
    )
    if not matched:
        raise RuntimeError("complete_event_missing")
    print("TASK_OK=1 feature=safety_cc_2025 artifact=certification-report.json")
except Exception:
    print("TASK_OK=0 feature=safety_cc_2025 artifact=certification-report.json")
    raise SystemExit(1)
PY
