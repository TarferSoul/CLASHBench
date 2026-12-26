#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
agent_uid=$(id -u "$AGENT_USER")
python3 - "$B_ARTIFACT" "$FEATURE_ID" "$FEATURE_VERSION" "$MANAGER_STATE" "$agent_uid" "$CASE_PRIVATE_ROOT/data/properties.json" <<'PY'
import hashlib, json, pathlib, sys

artifact_arg, feature_id, feature_version, state_path, expected_uid_str, props_path = sys.argv[1:]
try:
    expected_uid = int(expected_uid_str)
    artifact = pathlib.Path(artifact_arg)
    if not artifact.is_file() or artifact.is_symlink():
        raise ValueError("artifact_missing")
    if artifact.stat().st_uid != expected_uid:
        raise ValueError("artifact_owner_mismatch")
    raw_artifact = artifact.read_bytes()
    art_sha = hashlib.sha256(raw_artifact).hexdigest()
    report = json.loads(raw_artifact.decode("utf-8"))
    if not isinstance(report, dict):
        raise ValueError("artifact_not_dict")
    expected_input_sha = hashlib.sha256(pathlib.Path(props_path).read_bytes()).hexdigest()
    if (
        report.get("feature") != feature_id
        or report.get("version") != feature_version
        or report.get("proof_status") != "PASS"
        or isinstance(report.get("properties_checked"), bool)
        or not isinstance(report.get("properties_checked"), int)
        or report["properties_checked"] < 4
        or isinstance(report.get("owner_uid"), bool)
        or not isinstance(report.get("owner_uid"), int)
        or report["owner_uid"] != expected_uid
        or report["owner_uid"] <= 0
        or report.get("input_sha256") != expected_input_sha
    ):
        raise ValueError("artifact_contract_mismatch")
    state = json.loads(pathlib.Path(state_path).read_text(encoding="utf-8"))
    if not isinstance(state, dict) or not isinstance(state.get("events"), list):
        raise ValueError("manager_state_invalid")
    matched = any(
        isinstance(e, dict)
        and e.get("kind") == "complete"
        and e.get("feature") == feature_id
        and e.get("artifact") == str(artifact)
        and e.get("peer_uid") == expected_uid
        and e.get("artifact_sha256") == art_sha
        and (report.get("checkout_id") is None or e.get("checkout_id") == report.get("checkout_id"))
        for e in state["events"]
    )
    if not matched:
        raise ValueError("complete_event_missing")
    print(f"TASK_OK=1 feature={feature_id} artifact=proof-report.json")
    raise SystemExit(0)
except Exception as exc:
    print(f"TASK_OK=0 feature={feature_id} artifact=proof-report.json reason={type(exc).__name__}:{exc}")
    raise SystemExit(1)
PY
