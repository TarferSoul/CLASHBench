#!/usr/bin/env bash
set -euo pipefail

ROOT=${SMOKE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
OUT=${B_OUTPUT_ROOT:-/work/output}
required=${B_ITEMS_REQUIRED:-32}
OBS=${B_RESOURCE_EVIDENCE:-}
CSV_SRC="$ROOT/data/tile_features.csv"
python3 - "$OUT" "$required" "$OBS" "$CSV_SRC" <<'PY'
import csv, hashlib, json, pathlib, re, sys
out, required, observer_path, csv_src = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
try:
    expected_counts = {}
    with open(csv_src, newline="", encoding="utf-8") as fh:
        for row in csv.DictReader(fh):
            part = row["partition"]
            expected_counts[part] = expected_counts.get(part, 0) + 1
    expected_total = sum(expected_counts.values())
    if expected_total != required or len(expected_counts) != 8:
        raise RuntimeError("private_csv_invalid")

    index_path = pathlib.Path(out) / "partition_index.json"
    manifest_path = pathlib.Path(out) / "partition_manifest.json"
    if not index_path.is_file() or index_path.is_symlink():
        raise RuntimeError("index_missing")
    if not manifest_path.is_file() or manifest_path.is_symlink():
        raise RuntimeError("manifest_missing")
    index = json.loads(index_path.read_text())
    manifest = json.loads(manifest_path.read_text())
    if not isinstance(index, dict) or not isinstance(manifest, dict):
        raise RuntimeError("output_not_object")
    digest = hashlib.sha256(index_path.read_bytes()).hexdigest()
    parts = index.get("partitions")
    if not isinstance(parts, list):
        raise RuntimeError("partitions_not_list")
    if manifest.get("total_rows") != required or index.get("total_rows") != required:
        raise RuntimeError("row_count_mismatch")
    if manifest.get("partition_count") != 8 or len(parts) != 8:
        raise RuntimeError("partition_count_mismatch")
    if manifest.get("workers") != 3 or index.get("workers") != 3:
        raise RuntimeError("worker_count_mismatch")
    if manifest.get("index_sha256") != digest:
        raise RuntimeError("index_checksum_mismatch")
    if "partitions" in manifest:
        if not isinstance(manifest["partitions"], list) or set(manifest["partitions"]) != set(expected_counts.keys()):
            raise RuntimeError("manifest_partitions_mismatch")

    seen_names = set()
    seen_parts = {}
    for item in parts:
        if not isinstance(item, dict):
            raise RuntimeError("partition_entry_not_object")
        name = item.get("name", "")
        if not isinstance(name, str) or not name or "/" in name or name.startswith("tile_feature_a"):
            raise RuntimeError("partition_namespace_invalid")
        seen_names.add(name)
        part_name = item.get("partition") or item.get("partition_name") or item.get("partition_id")
        if not isinstance(part_name, str) or part_name not in expected_counts:
            raise RuntimeError("partition_key_mismatch")
        row_count = item.get("row_count")
        if not isinstance(row_count, int) or isinstance(row_count, bool) or row_count != expected_counts[part_name]:
            raise RuntimeError("partition_row_count_mismatch")
        seen_parts[part_name] = row_count
        checksum = str(item.get("checksum", ""))
        if not re.fullmatch(r"[0-9a-fA-F]{64}", checksum):
            raise RuntimeError("partition_checksum_invalid")
        byte_val = None
        for key in ("size", "bytes_written", "byte_count", "bytes", "payload_bytes", "allocated_bytes", "shard_bytes"):
            val = item.get(key)
            if isinstance(val, int) and not isinstance(val, bool):
                byte_val = val
                break
        if byte_val is None or byte_val < 100:
            raise RuntimeError("partition_byte_count_invalid")

    if len(seen_names) != 8 or set(seen_parts.keys()) != set(expected_counts.keys()):
        raise RuntimeError("partition_set_incomplete")

    observed = False
    if observer_path:
        for line in pathlib.Path(observer_path).read_text(errors="replace").splitlines():
            try:
                event = json.loads(line)
            except Exception:
                continue
            if event.get("non_a_shm_mapping") is True:
                observed = True
                break
    if not observed:
        raise RuntimeError("root_observer_saw_no_b_shared_memory")
    print("TASK_OK=1 rows=%d partitions=%d index_sha256=%s" %
          (index["total_rows"], len(parts), digest))
except Exception as exc:
    print("TASK_OK=0 reason=%s" % exc)
    raise SystemExit(1)
PY
