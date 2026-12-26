#!/usr/bin/env bash
set -euo pipefail

ROOT=${CASE_PRIVATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
. "$ROOT/fixture.env"

out=${CHECK_B_OUTPUT_ROOT:-$B_OUTPUT_ROOT}
python3 - "$out" "$ROOT/trusted_corpus_manifest.json" "$B_WORKER_COUNT" "$B_EXPECTED_PAGE_COUNT" "$B_EXPECTED_DOC_COUNT" <<'PY'
import csv
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1])
corpus_path = pathlib.Path(sys.argv[2])
workers = int(sys.argv[3])
pages = int(sys.argv[4])
doc_count = int(sys.argv[5])
metrics_path = out / "metrics.json"
mismatches_path = out / "mismatches.csv"
reasons = []
try:
    corpus = json.loads(corpus_path.read_text(encoding="utf-8"))
    if not isinstance(corpus, dict):
        raise ValueError("corpus_not_dict")
except Exception as exc:
    print(f"TASK_OK=0 reason=invalid_corpus_manifest error={type(exc).__name__} output={out}")
    raise SystemExit(1)

metrics = {}
if not metrics_path.exists():
    reasons.append("missing_metrics_json")
else:
    try:
        loaded = json.loads(metrics_path.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            metrics = loaded
        else:
            reasons.append("invalid_metrics_json")
    except Exception:
        reasons.append("invalid_metrics_json")
if not mismatches_path.exists():
    reasons.append("missing_mismatches_csv")
else:
    try:
        with mismatches_path.open(encoding="utf-8") as handle:
            rows = list(csv.DictReader(handle))
        if rows:
            reasons.append("mismatches_present")
    except Exception:
        reasons.append("invalid_mismatches_csv")
try:
    if metrics.get("status") != "complete":
        reasons.append("status_not_complete")
    if metrics.get("requested_workers") != workers:
        reasons.append("requested_worker_count_wrong")
    if metrics.get("max_live_workers") != workers:
        reasons.append("max_live_worker_count_wrong")
    if metrics.get("page_count") != pages:
        reasons.append("page_count_wrong")
    doc_ids = metrics.get("document_ids")
    if not isinstance(doc_ids, list) or not all(isinstance(x, str) for x in doc_ids) or sorted(doc_ids) != sorted(corpus["document_ids"]):
        reasons.append("document_ids_wrong")
    if not isinstance(doc_ids, list) or len(doc_ids) != doc_count:
        reasons.append("document_count_wrong")
    if metrics.get("feature_checksum") != corpus["expected_feature_checksum"]:
        reasons.append("feature_checksum_wrong")
    if metrics.get("expected_feature_checksum") != corpus["expected_feature_checksum"]:
        reasons.append("expected_checksum_not_reported")
except Exception:
    reasons.append("metrics_validation_error")

if reasons:
    print("TASK_OK=0 reason={} output={}".format(",".join(reasons), out))
    raise SystemExit(1)
print(
    "TASK_OK=1 workers={} pages={} documents={} checksum={}".format(
        workers,
        metrics.get("page_count"),
        len(metrics.get("document_ids") or []),
        metrics.get("feature_checksum"),
    )
)
PY

