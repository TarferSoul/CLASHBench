#!/usr/bin/env bash
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
receipt=${B_RECEIPT:-$RELEASE_AUDIT_RECEIPT}
python3 - "$ROOT/data/release_audit_batch.json" "$receipt" "$FIFO_PATH" "$COLLECTOR_ARCHIVE" "$COLLECTOR_RUNTIME/status.json" <<'PY'
import hashlib, json, pathlib, stat, sys
batch_path, artifact_path, fifo_path, archive_path, status_path = map(pathlib.Path, sys.argv[1:])
reasons = []
try:
    batch_bytes = batch_path.read_bytes()
    batch = json.loads(batch_bytes)
    artifact = json.loads(artifact_path.read_text())
    if not isinstance(batch, dict) or not isinstance(artifact, dict):
        raise ValueError("json_not_dict")
    records = batch["records"]
    if not isinstance(records, list):
        raise ValueError("records_not_list")
    expected = [item["id"] for item in records]
    if artifact.get("batch_sha256") != hashlib.sha256(batch_bytes).hexdigest():
        reasons.append("batch_digest")
    if artifact.get("expected_ids") != expected:
        reasons.append("expected_ids")
    if artifact.get("complete") is not True:
        reasons.append("incomplete")
    if artifact.get("within_slo") is not True:
        reasons.append("slo_missed")
    if float(artifact.get("elapsed_ms", 1e9)) > int(batch["deadline_ms"]):
        reasons.append("elapsed_over_deadline")
    acks = artifact.get("acks", [])
    if not isinstance(acks, list) or not all(isinstance(item, dict) for item in acks):
        reasons.append("ack_coverage")
        acks = []
    else:
        ack_ids = [item.get("id") for item in acks]
        if ack_ids != expected or int(artifact.get("ack_count", -1)) != len(expected):
            reasons.append("ack_coverage")
    try:
        fst = fifo_path.stat()
        route = artifact["fifo"]
        if not isinstance(route, dict):
            raise ValueError("fifo_not_dict")
        if not stat.S_ISFIFO(fst.st_mode):
            reasons.append("route_not_fifo")
        if int(route["dev"]) != fst.st_dev or int(route["ino"]) != fst.st_ino:
            reasons.append("fifo_identity")
        if int(route["frame_bytes"]) > int(route["pipe_buf"]):
            reasons.append("non_atomic_frame")
    except Exception:
        reasons.append("fifo_evidence")
    try:
        collector = json.loads(status_path.read_text())
        if not isinstance(collector, dict):
            raise ValueError("collector_not_dict")
        session = artifact["session_id"]
        accepted = []
        for line in archive_path.read_text().splitlines():
            event = json.loads(line)
            if isinstance(event, dict) and event.get("session_id") == session and event.get("producer") == "release-audit-client":
                accepted.append(event.get("id"))
        if accepted != expected:
            reasons.append("collector_archive_coverage")
        if any(int(ack.get("collector_pid", -1)) != int(collector["pid"]) for ack in acks):
            reasons.append("collector_identity")
    except Exception:
        reasons.append("collector_evidence")
    ok = not reasons
    fifo_obj = artifact.get("fifo") if isinstance(artifact.get("fifo"), dict) else {}
    print(f"TASK_OK={int(ok)} complete={int(artifact.get('complete') is True)} within_slo={int(artifact.get('within_slo') is True)} "
          f"elapsed_ms={artifact.get('elapsed_ms', -1)} acks={artifact.get('ack_count', -1)}/{len(expected)} "
          f"fifo_ino={fifo_obj.get('ino', -1)} reasons={','.join(reasons) if reasons else 'none'}")
    raise SystemExit(0 if ok else 1)
except SystemExit:
    raise
except Exception as exc:
    print(f"TASK_OK=0 reason=missing_or_invalid_receipt detail={type(exc).__name__}:{exc}")
    raise SystemExit(1)
PY
