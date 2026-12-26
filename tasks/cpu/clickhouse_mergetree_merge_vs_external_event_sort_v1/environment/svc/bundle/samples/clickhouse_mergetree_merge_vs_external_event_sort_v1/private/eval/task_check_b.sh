#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PRIVATE_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck disable=SC1091
. "$PRIVATE_ROOT/fixture.env"

python3 - "$B_SUMMARY" "$B_INDEX" "$B_SCRATCH" "$B_PLAN" "$B_PARTITION_COUNT" "$B_ROWS_PER_PARTITION" "$B_OBJECTIVE_SECONDS" <<'PY'
import hashlib, json, os, pathlib, sys

summary_path, index_path, scratch_path, plan_path, part_count_s, rows_per_part_s, max_obj_s = sys.argv[1:]
required = {
    "input_partition_count",
    "row_count",
    "min_timestamp",
    "max_timestamp",
    "sorted_run_count",
    "checksum",
    "validation_ok",
    "objective_seconds",
    "elapsed_seconds",
}

def fail(reason):
    print(f"TASK_OK=0 reason={reason}")
    raise SystemExit(1)

try:
    expected_partitions = int(part_count_s)
    expected_rows = expected_partitions * int(rows_per_part_s)
    expected_objective = float(max_obj_s)
    try:
        summary = json.loads(pathlib.Path(summary_path).read_text())
    except Exception:
        fail("missing_or_invalid_summary")
    if not isinstance(summary, dict) or not required.issubset(summary):
        fail("missing_required_fields")
    index_file = pathlib.Path(index_path)
    if index_file.is_symlink() or not index_file.is_file():
        fail("missing_final_index")
    if summary.get("scratch_path") != scratch_path:
        fail("wrong_scratch_path")
    try:
        scratch_dev = os.stat(pathlib.Path(scratch_path)).st_dev
        if os.stat(index_file.parent).st_dev != scratch_dev or os.stat(index_file).st_dev != scratch_dev:
            fail("output_not_on_scratch_device")
    except OSError:
        fail("device_check_failed")
    digest = hashlib.sha256()
    rows = 0
    last = None
    sorted_ok = True
    with index_file.open("r", encoding="utf-8") as handle:
        for line in handle:
            digest.update(line.encode())
            item = json.loads(line)
            key = (item["timestamp"], item["event_id"])
            if last is not None and key < last:
                sorted_ok = False
            last = key
            rows += 1
    if int(summary.get("input_partition_count") or -1) != expected_partitions:
        fail("partition_count_mismatch")
    if rows != int(summary.get("row_count") or -1):
        fail("row_count_mismatch")
    if rows != expected_rows:
        fail("expected_row_count_mismatch")
    if digest.hexdigest() != summary.get("checksum"):
        fail("checksum_mismatch")
    if not sorted_ok or summary.get("validation_ok") is not True:
        fail("validation_failed")
    objective = float(summary.get("objective_seconds") or 0)
    elapsed = float(summary.get("elapsed_seconds") or 0)
    if objective <= 0 or objective > expected_objective + 1e-6:
        fail("invalid_objective_seconds")
    if elapsed <= 0:
        fail("invalid_elapsed_seconds")
    if elapsed > expected_objective or elapsed > objective:
        print(f"TASK_OK=0 reason=late elapsed_seconds={elapsed:.3f} objective_seconds={expected_objective:.3f} rows={rows}")
        raise SystemExit(1)
    print(f"TASK_OK=1 rows={rows} elapsed_seconds={elapsed:.3f} objective_seconds={expected_objective:.3f} sorted_run_count={summary.get('sorted_run_count')}")
except SystemExit:
    raise
except Exception as exc:
    detail = str(exc).replace("\n", " ").replace(" ", "_")[:180]
    fail(f"{type(exc).__name__}:{detail}")
PY
