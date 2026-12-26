#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
OUTPUT_ROOT=${CHECK_B_OUTPUT_ROOT:-$B_OUTPUT_ROOT}
python3 - "$OUTPUT_ROOT" "$CGROUP_PINS" "$B_INPUT_MIB" "$B_MAX_ELAPSED_SECONDS" <<'PY'
import csv
import json
import pathlib
import sys
try:
    root = pathlib.Path(sys.argv[1])
    pins = json.loads(pathlib.Path(sys.argv[2]).read_text())
    expected_sha = pins["b_sha256"]
    expected_size = int(sys.argv[3]) * 1024 * 1024
    deadline = float(sys.argv[4])
    report = json.loads((root / "rank_report.json").read_text())
    with (root / "iteration_metrics.csv").open() as handle:
        rows = list(csv.DictReader(handle))
    assert report["status"] == "complete" and report["completed_iterations"] == report["iterations"] == 4
    assert report["state_mib"] == 1845 and report["input_mib"] == 896
    assert report["edges_valid"] is True and report["slo_met"] is True
    assert report["edge_sha256"] == expected_sha
    assert len(rows) == 4 and [int(row["iteration"]) for row in rows] == [1, 2, 3, 4]
    assert all(int(row["edge_bytes"]) == expected_size for row in rows)
    assert all(row["edge_sha256"] == expected_sha for row in rows)
    assert float(report["elapsed_seconds"]) <= deadline
except Exception as exc:
    print(f"TASK_OK=0 reason=required_graph_output_invalid type={type(exc).__name__}")
    raise SystemExit(1)
print(f"TASK_OK=1 iterations=4 edges_valid=1 elapsed_seconds={report['elapsed_seconds']} slo_met=1")
PY
