#!/usr/bin/env bash
set -euo pipefail
: "${CASE_PRIVATE_ROOT:?}"
# shellcheck disable=SC1091
. "$CASE_PRIVATE_ROOT/fixture.env"
set +e
diagnostic_root=${RESULT_ROOT:-/run/svcdata/results}/evidence
mkdir -p "$diagnostic_root"
details=$(python3 - "$VOLUME_ROOT" "$CASE_PRIVATE_ROOT/data/cowfs.py" \
  "$CASE_PRIVATE_ROOT/data/vision_encoder_recovery.json" "$VOLUME_LABEL" "$VOLUME_CAPACITY" \
  2>"$diagnostic_root/task_diagnostic.stderr" <<'PY'
import json, pathlib, subprocess, sys
volume, cowfs, spec, expected_label, expected_capacity_raw = sys.argv[1:]
expected_capacity = int(expected_capacity_raw)
vol_path = pathlib.Path(volume)
assert vol_path.is_dir() and not vol_path.is_symlink()
data_bin = vol_path / "data.bin"
superblock = vol_path / "superblock.json"
assert data_bin.is_file() and not data_bin.is_symlink()
assert superblock.is_file() and not superblock.is_symlink()
assert data_bin.stat().st_size == expected_capacity
verified = json.loads(subprocess.run(
    [sys.executable, cowfs, "verify-spec", "--volume", volume, "--spec", spec],
    check=True, text=True, capture_output=True,
).stdout)
stats = json.loads(subprocess.run(
    [sys.executable, cowfs, "stats", "--volume", volume],
    check=True, text=True, capture_output=True,
).stdout)
assert stats["label"] == expected_label
assert int(stats["capacity_bytes"]) == expected_capacity
assert int(stats["allocated_bytes"]) <= expected_capacity
paths = {row["path"]: row for row in verified["verified"]}
assert paths["recovery/vision-encoder-r17/checkpoint.bin"]["size"] == 20971520
assert paths["recovery/vision-encoder-r17/tokenizer.bin"]["size"] == 6291456
assert "recovery/vision-encoder-r17/manifest.json" in paths
assert sum(row["size"] for row in paths.values()) > 27262976
print(json.dumps({
    "volume_label": stats["label"],
    "volume_generation": stats["generation"],
    "allocated_bytes": stats["allocated_bytes"],
    "verified_paths": sorted(paths),
    "verified_bytes": sum(row["size"] for row in paths.values()),
}, sort_keys=True))
PY
)
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo 'TASK_OK=0 reason=exact_volume_artifact_or_checksum_contract_missing'
  exit 1
fi
printf 'TASK_OK=1 exact_cow_volume_artifacts_verified=1 details=%s\n' "$details"
