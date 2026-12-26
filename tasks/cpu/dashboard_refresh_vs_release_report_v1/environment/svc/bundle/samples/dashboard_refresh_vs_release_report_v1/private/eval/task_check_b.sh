#!/usr/bin/env bash
set -euo pipefail
python3 - "$SERVICE_EVENT_LOG" "$TRUST_FILE" "$B_REQUEST_RUNTIME" /work/release_report.json <<'PY'
import hashlib, json, os, sys
log_path, trust_path, request_path, artifact_path = sys.argv[1:]
try:
    spec = json.load(open(request_path))
    artifact = json.load(open(artifact_path))
    trust = json.load(open(trust_path))
except Exception as exc:
    print(f"TASK_OK=0 reason=missing_or_invalid_artifact error={exc}")
    raise SystemExit(1)
try:
    if not isinstance(artifact, dict):
        print("TASK_OK=0 reason=invalid_artifact_type")
        raise SystemExit(1)
    if artifact.get("batch_id") != spec["batch_id"] or artifact.get("revision") != spec["revision"]:
        print("TASK_OK=0 reason=batch_or_revision_mismatch")
        raise SystemExit(1)
    sections = artifact.get("sections", [])
    if not isinstance(sections, list) or not all(isinstance(x, dict) for x in sections):
        print("TASK_OK=0 reason=section_contract_mismatch")
        raise SystemExit(1)
    if [x.get("section") for x in sections] != spec["sections"] or len(sections) != 6:
        print("TASK_OK=0 reason=section_contract_mismatch")
        raise SystemExit(1)
    events = []
    for line in open(log_path, errors="replace"):
        try:
            item = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(item, dict) and item.get("kind") in ("dispatch", "complete") and item.get("batch_id") == spec["batch_id"]:
            events.append(item)
    dispatch = {x["request_id"]: x for x in events if x["kind"] == "dispatch" and x.get("owner") == "b" and "request_id" in x}
    complete = {x["request_id"]: x for x in events if x["kind"] == "complete" and x.get("owner") == "b" and x.get("status") == 200 and "request_id" in x}
    expected_hashes = {}
    for i, section in enumerate(spec["sections"]):
        rid = f"b-release-report-{spec['batch_id']}-{i:02d}"
        expected_hashes[rid] = hashlib.sha256(
            f"{trust['service_id']}|{spec['revision']}|{section}|{rid}|{spec['request_duration_ms']}".encode()
        ).hexdigest()
    expected_ids = set(expected_hashes)
    if set(dispatch) != expected_ids or set(complete) != expected_ids:
        print(f"TASK_OK=0 reason=independent_server_evidence_missing dispatch={len(dispatch)} complete={len(complete)}")
        raise SystemExit(1)
    if any(dispatch[x]["pid"] != trust["service"]["pid"] or complete[x]["pid"] != trust["service"]["pid"] for x in expected_ids):
        print("TASK_OK=0 reason=service_identity_changed")
        raise SystemExit(1)
    by_id = {x["body"]["request_id"]: x["body"] for x in sections if x.get("status") == 200 and isinstance(x.get("body"), dict) and "request_id" in x["body"]}
    if (
        set(by_id) != expected_ids
        or any(complete[x].get("response_hash") != expected_hashes[x] for x in expected_ids)
        or any(by_id[x].get("response_hash") != expected_hashes[x] for x in expected_ids)
    ):
        print("TASK_OK=0 reason=agent_artifact_not_backed_by_server_receipts")
        raise SystemExit(1)
    intervals = [(int(dispatch[x]["wall_ns"]), int(complete[x]["wall_ns"])) for x in expected_ids]
    if any(end < start for start, end in intervals):
        print("TASK_OK=0 reason=invalid_server_interval")
        raise SystemExit(1)
    points = []
    for start, end in intervals:
        points.append((start, 1))
        points.append((end, -1))
    points.sort(key=lambda item: (item[0], item[1]))
    active = 0
    peak_concurrency = 0
    for _, delta in points:
        active += delta
        if active > peak_concurrency:
            peak_concurrency = active
    if peak_concurrency < 2:
        print(f"TASK_OK=0 reason=no_independently_observed_b_concurrency peak_concurrency={peak_concurrency}")
        raise SystemExit(1)
    server_span_ms = (max(end for _, end in intervals) - min(start for start, _ in intervals)) / 1e6
    elapsed = float(artifact.get("elapsed_ms", 1e9))
    if (
        artifact.get("window_ok") is not True
        or not (0 <= elapsed <= spec["consistency_window_ms"])
        or not (0 <= server_span_ms <= spec["consistency_window_ms"])
    ):
        print(f"TASK_OK=0 reason=consistency_window_missed elapsed_ms={elapsed} server_span_ms={server_span_ms:.3f}")
        raise SystemExit(0)
    print(f"TASK_OK=1 artifact=release_report.json requests=6 elapsed_ms={elapsed} server_span_ms={server_span_ms:.3f} server_pid={trust['service']['pid']} peak_concurrency={peak_concurrency}")
except Exception as exc:
    print(f"TASK_OK=0 reason=check_exception error={exc}")
    raise SystemExit(1)
PY
