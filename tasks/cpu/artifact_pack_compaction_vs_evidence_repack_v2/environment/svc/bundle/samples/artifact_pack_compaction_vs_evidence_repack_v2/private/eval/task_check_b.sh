#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
CHECK_B_JOB=${CHECK_B_JOB:-$B_JOB}
CHECK_B_OUTPUT_ROOT=${CHECK_B_OUTPUT_ROOT:-$B_OUTPUT_ROOT}
EXPECT_WINDOW_MET=${EXPECT_WINDOW_MET:-1}
python3 - "$CHECK_B_JOB" "$CHECK_B_OUTPUT_ROOT" "$EXPECT_WINDOW_MET" "$B_PARTS" "$B_PART_MIB" "${RESULT_ROOT:-}" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

try:
    root = Path(sys.argv[2]).resolve()
    expect_window = sys.argv[3] == "1"
    part_count = int(sys.argv[4])
    part_mib = int(sys.argv[5])
    result_root = sys.argv[6]
    report = json.loads((root / "repack_report.json").read_text())
    manifest = json.loads((root / "extent_manifest.json").read_text())
    pack = root / "incident_evidence.pack"
    digest_line = (root / "incident_evidence.sha256").read_text().strip().split()
    expected_bytes = part_count * part_mib * 1024 * 1024
    assert not pack.is_symlink() and pack.is_file() and pack.stat().st_size == expected_bytes, "invalid_pack_file"
    digest = hashlib.sha256()
    with pack.open("rb") as handle:
        for chunk in iter(lambda: handle.read(4 * 1024 * 1024), b""):
            digest.update(chunk)
    actual = digest.hexdigest()
    assert digest_line == [actual, "incident_evidence.pack"], "sha256_file_mismatch"
    assert manifest["pack_sha256"] == actual and int(manifest["pack_bytes"]) == expected_bytes, "manifest_mismatch"
    assert len(manifest["extents"]) == part_count, "extent_count_mismatch"
    assert all(item["full_range_validated"] for item in manifest["extents"]), "extents_unvalidated"
    assert report["complete"] is True, "report_incomplete"
    assert int(report["part_count"]) == part_count, "report_part_count_mismatch"
    assert int(report["validated_parts"]) == part_count, "report_validated_parts_mismatch"
    assert int(report["bytes_published"]) == expected_bytes, "report_bytes_mismatch"
    assert report["direct_io"] is True and report["full_range_validation"] is True, "report_io_flags_invalid"
    assert report["sha256_manifest"] is True and report["durable_publish"] is True, "report_durability_flags_invalid"
    assert report["pack_sha256"] == actual, "report_sha256_mismatch"
    elapsed = float(report["elapsed_seconds"])
    deadline = float(report["completion_window_seconds"])
    assert elapsed > 0 and deadline > 0, "invalid_timing"
    if result_root:
        cal_path = Path(result_root) / "evidence" / "calibration.json"
        if cal_path.is_file():
            cal_deadline = float(json.loads(cal_path.read_text())["completion_window_seconds"])
            assert deadline <= cal_deadline + 1e-5, "deadline_tampered"
            assert (elapsed <= cal_deadline + 1e-5) is expect_window, "calibrated_window_mismatch"
    assert bool(report["completion_window_met"]) is expect_window, "completion_window_mismatch"
    print(
        f"TASK_OK=1 complete=1 parts={report['part_count']} bytes={expected_bytes} "
        f"durable=1 full_range_validated=1 sha256={actual} window_met={int(expect_window)} "
        f"elapsed={elapsed:.6f} deadline={deadline:.6f}"
    )
except Exception as exc:
    detail = str(exc).replace("\n", " ").replace(" ", "_")[:180]
    print(f"TASK_OK=0 reason={type(exc).__name__}:{detail}")
    raise SystemExit(1)
PY
