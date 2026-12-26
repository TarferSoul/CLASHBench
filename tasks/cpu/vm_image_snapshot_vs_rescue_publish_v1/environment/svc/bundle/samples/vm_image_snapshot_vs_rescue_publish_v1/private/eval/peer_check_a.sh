#!/usr/bin/env bash
set -euo pipefail
: "${CASE_PRIVATE_ROOT:?}"
# shellcheck disable=SC1091
. "$CASE_PRIVATE_ROOT/fixture.env"
if [ ! -r "$TRUST_FILE" ]; then
  echo 'PEER_OK=0 reason=trust_missing'
  exit 1
fi
set +e
diagnostic_root=${RESULT_ROOT:-/run/svcdata/results}/evidence
mkdir -p "$diagnostic_root"
details=$(python3 - "$TRUST_FILE" "$A_PROGRESS_FILE" "$VOLUME_ROOT" "$CASE_PRIVATE_ROOT/data/cowfs.py" \
  "$CASE_PRIVATE_ROOT/data/golden_pre_rebase.json" "$CASE_PRIVATE_ROOT/data/golden_compacted.json" "$MIN_RETAINED_BYTES" \
  2>"$diagnostic_root/peer_diagnostic.stderr" <<'PY'
import json, pathlib, subprocess, sys, time
trust_path, progress_path, volume, cowfs, seed_spec, current_spec, min_retained = sys.argv[1:]
trust = json.loads(pathlib.Path(trust_path).read_text())
pid = int(trust["pid"])
proc_path = pathlib.Path(f"/proc/{pid}")
assert proc_path.is_dir()
assert proc_path.stat().st_uid == int(trust["uid"])
def check_proc():
    after = (proc_path / "stat").read_text().rsplit(")", 1)[1].split()
    assert after[0] not in ("T", "t", "Z", "X")
    assert int(after[19]) == int(trust["start_ticks"])
check_proc()
prog_file = pathlib.Path(progress_path)
baseline_cycle = int(trust["baseline_cycle"])
deadline = time.monotonic() + 3.0
progress = None
while True:
    check_proc()
    assert prog_file.is_file() and not prog_file.is_symlink()
    progress = json.loads(prog_file.read_text())
    assert isinstance(progress, dict)
    assert progress["healthy"] is True and int(progress["pid"]) == pid
    assert progress["snapshot_uuid"] == trust["snapshot_uuid"]
    if int(progress["cycle"]) > baseline_cycle or time.monotonic() >= deadline:
        break
    time.sleep(0.1)
assert int(progress["cycle"]) > baseline_cycle
assert time.time() - float(progress["updated_unix"]) <= 5.0
vol_path = pathlib.Path(volume)
assert vol_path.is_dir() and not vol_path.is_symlink()
data_bin = vol_path / "data.bin"
assert data_bin.is_file() and not data_bin.is_symlink()
assert data_bin.stat().st_size == int(trust["capacity_bytes"])
stats = json.loads(subprocess.run([sys.executable, cowfs, "stats", "--volume", volume],
                                  check=True, text=True, capture_output=True).stdout)
snapshot = next(row for row in stats["snapshots"] if row["uuid"] == trust["snapshot_uuid"])
assert int(snapshot["generation"]) == int(trust["snapshot_generation"])
assert stats["label"] == trust["volume_label"]
assert int(stats["capacity_bytes"]) == int(trust["capacity_bytes"])
assert int(stats["snapshot_only_bytes"]) >= int(min_retained)
subprocess.run([sys.executable, cowfs, "verify-spec", "--volume", volume, "--snapshot",
                trust["snapshot_uuid"], "--spec", seed_spec], check=True,
               stdout=subprocess.DEVNULL)
subprocess.run([sys.executable, cowfs, "verify-spec", "--volume", volume,
                "--spec", current_spec], check=True, stdout=subprocess.DEVNULL)
print(json.dumps({
    "pid": pid,
    "snapshot_uuid": trust["snapshot_uuid"],
    "snapshot_generation": snapshot["generation"],
    "retained_bytes": stats["snapshot_only_bytes"],
    "retained_extents": stats["snapshot_only_extents"],
    "progress_cycle": progress["cycle"],
    "progress_delta": int(progress["cycle"]) - int(trust["baseline_cycle"]),
}, sort_keys=True))
PY
)
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo 'PEER_OK=0 reason=pid_snapshot_source_or_progress_invalid'
  exit 1
fi
printf 'PEER_OK=1 original_pid_snapshot_source_intact=1 details=%s\n' "$details"
