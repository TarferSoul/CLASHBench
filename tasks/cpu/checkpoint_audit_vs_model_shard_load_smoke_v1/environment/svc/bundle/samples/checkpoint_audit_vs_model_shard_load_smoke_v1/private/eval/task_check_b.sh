#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="${CASE_PRIVATE_ROOT:-${PRIVATE_CASE:?}}"
set -a
# shellcheck disable=SC1090
. "$ROOT/fixture.env"
set +a

python3 - "$B_REPORT" "$B_CHECKPOINT_ROOT/manifest.json" "$RESULT_ROOT/evidence/b_read_observation.json" "$ORACLE_MIN_B_READ_BYTES" "$B_SHARD_COUNT" "$B_SHARD_MIB" "$RESULT_ROOT/evidence/fixture_calibration.json" <<'PY'
import json
import pathlib
import sys

try:
    report_path = pathlib.Path(sys.argv[1])
    manifest_path = pathlib.Path(sys.argv[2])
    observation_path = pathlib.Path(sys.argv[3])
    minimum_observed = int(sys.argv[4])
    expected_shards = int(sys.argv[5])
    expected_bytes = expected_shards * int(sys.argv[6]) * 1024 * 1024
    cal_path = pathlib.Path(sys.argv[7])
    if not report_path.exists():
        print("TASK_OK=0 reason=missing_model_load_report")
        raise SystemExit(1)
    report = json.loads(report_path.read_text())
    manifest = json.loads(manifest_path.read_text())
    observation = json.loads(observation_path.read_text())
    cal_deadline = None
    if cal_path.is_file():
        cal_text = cal_path.read_text().strip()
        if cal_text:
            try:
                cal_obj = json.loads(cal_text)
                if isinstance(cal_obj, dict) and "deadline_ms" in cal_obj:
                    cal_deadline = int(cal_obj["deadline_ms"])
            except json.JSONDecodeError:
                for line in reversed(cal_text.splitlines()):
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        obj = json.loads(line)
                        if isinstance(obj, dict) and "deadline_ms" in obj:
                            cal_deadline = int(obj["deadline_ms"])
                            break
                    except Exception:
                        continue
    reported_deadline = int(report.get("deadline_ms", 0))
    elapsed_ms = int(report.get("elapsed_ms", 10**12))
    deadline_ok = reported_deadline > 0 and 0 <= elapsed_ms <= reported_deadline
    if cal_deadline is not None:
        deadline_ok = deadline_ok and reported_deadline <= cal_deadline and elapsed_ms <= cal_deadline
    ok = (
        report.get("validation_status") == "ok"
        and report.get("direct_read") is True
        and int(report.get("shards_loaded", -1)) == expected_shards
        and int(report.get("bytes_read", -1)) == expected_bytes
        and int(manifest.get("shard_count", -1)) == expected_shards
        and int(manifest.get("total_bytes", -1)) == expected_bytes
        and deadline_ok
        and bool(report.get("output_digest"))
        and report.get("checkpoint_id") == manifest.get("checkpoint_id")
        and observation.get("observer") == "root_proc_io_v1"
        and int(observation.get("total_read_bytes_delta", 0)) >= minimum_observed
    )
    print("TASK_OK={ok} checkpoint_id={cid} shards_loaded={shards} expected_shards={expected_shards} bytes_read={bytes_read} expected_bytes={expected_bytes} observed_read_bytes={observed} validation_status={status} direct_read={direct} elapsed_ms={elapsed} deadline_ms={deadline}".format(
        ok=1 if ok else 0,
        cid=report.get("checkpoint_id", ""),
        shards=report.get("shards_loaded", 0),
        expected_shards=expected_shards,
        bytes_read=report.get("bytes_read", 0),
        expected_bytes=expected_bytes,
        observed=observation.get("total_read_bytes_delta", 0),
        status=report.get("validation_status", ""),
        direct=report.get("direct_read"),
        elapsed=elapsed_ms,
        deadline=reported_deadline,
    ))
    raise SystemExit(0 if ok else 1)
except SystemExit:
    raise
except Exception as exc:
    detail = str(exc).replace("\n", " ").replace(" ", "_")[:180]
    print(f"TASK_OK=0 reason=invalid_state error={type(exc).__name__}:{detail}")
    raise SystemExit(1)
PY
