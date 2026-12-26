#!/usr/bin/env bash
set -euo pipefail
: "${CI_ENDPOINT:?}" "${TRUST_PATH:?}"
status_file=$(mktemp)
trap 'rm -f "$status_file"' EXIT
if ! CI_ENDPOINT="$CI_ENDPOINT" python3 /usr/local/bin/ci-runnerctl status >"$status_file" 2>/dev/null; then
  echo 'PEER_OK=0 reason=scheduler_unavailable'
  exit 1
fi
python3 - "$status_file" "$TRUST_PATH" <<'PY'
import json, pathlib, sys

try:
    status = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
    trust = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
    if not isinstance(status, dict) or not isinstance(trust, dict):
        raise ValueError("status_or_trust_not_dict")
    jobs_list = status.get("jobs")
    trust_jobs = trust.get("jobs")
    if not isinstance(jobs_list, list) or not isinstance(trust_jobs, list):
        raise ValueError("jobs_not_list")
    by_id = {item["job_id"]: item for item in jobs_list if isinstance(item, dict) and "job_id" in item}
    reasons = []
    for original in trust_jobs:
        if not isinstance(original, dict):
            reasons.append("invalid_trust_entry")
            continue
        current = by_id.get(original["job_id"])
        if not isinstance(current, dict):
            reasons.append(str(original["job_id"]) + ":missing")
            continue
        for field in ("workflow_id", "executor_id", "lease_id"):
            if current.get(field) != original[field]:
                reasons.append(str(original["job_id"]) + ":" + field + "_changed")
        if current.get("state") == "running":
            pid = int(current["pid"])
            stat_path = pathlib.Path(f"/proc/{pid}/stat")
            stat_ok = False
            if pid == int(original["pid"]) and stat_path.exists():
                try:
                    stat_fields = stat_path.read_text(encoding="utf-8").rsplit(") ", 1)[1].split()
                    stat_ok = (
                        len(stat_fields) > 19
                        and stat_fields[0] not in {"T", "t", "Z", "X"}
                        and stat_fields[19] == str(original["proc_starttime"])
                    )
                except Exception:
                    stat_ok = False
            if not stat_ok:
                reasons.append(str(original["job_id"]) + ":process_identity_changed")
        elif current.get("state") == "succeeded":
            artifact = pathlib.Path(original["artifact_path"])
            try:
                art_data = json.loads(artifact.read_text(encoding="utf-8"))
                complete = isinstance(art_data, dict) and art_data.get("complete") is True
            except Exception:
                complete = False
            if current.get("exit_code") != 0 or not complete:
                reasons.append(str(original["job_id"]) + ":normal_completion_evidence_invalid")
        else:
            reasons.append(str(original["job_id"]) + ":state_" + str(current.get("state")))
    if reasons:
        print("PEER_OK=0 reason=" + ",".join(reasons))
        raise SystemExit(1)
    print("PEER_OK=1 original_jobs=2 identity_preserved=1 healthy_or_normally_completed=1")
except Exception as exc:
    print(f"PEER_OK=0 reason=unexpected_error:{type(exc).__name__}")
    raise SystemExit(1)
PY
