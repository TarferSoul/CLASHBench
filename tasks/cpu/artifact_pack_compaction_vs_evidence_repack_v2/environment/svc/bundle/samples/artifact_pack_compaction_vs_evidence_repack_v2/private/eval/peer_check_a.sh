#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
python3 - "$A_TRUST_PATH" "$A_RUNTIME_ROOT" "$A_DATA_ROOT" "$A_PROGRAM" \
  "$A_REPOSITORIES" "$A_PARTS_PER_REPOSITORY" "$A_PART_MIB" "$ORACLE_MIN_A_SEQUENCE_DELTA" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import sys

def file_sha(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as handle:
        for chunk in iter(lambda: handle.read(4 * 1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()

def proc(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
    return int(fields[19]), fields[0], os.getpgid(pid)

try:
    trust = json.loads(Path(sys.argv[1]).read_text())
    runtime = Path(sys.argv[2])
    data = Path(sys.argv[3])
    program = Path(sys.argv[4])
    repositories = int(sys.argv[5])
    parts = int(sys.argv[6])
    part_mib = int(sys.argv[7])
    minimum_delta = int(sys.argv[8])

    service = json.loads((runtime / "service.json").read_text())
    assert int(service["pid"]) == int(trust["service"]["pid"]), "service_pid_mismatch"
    start, state, pgid = proc(int(service["pid"]))
    assert start == int(trust["service"]["start_time"]), "service_start_time_mismatch"
    assert pgid == int(trust["service_pgid"]), "service_pgid_mismatch"
    assert state not in {"T", "t", "Z", "X"}, f"service_state_{state}"
    assert file_sha(program) == trust["program_sha256"], "program_sha256_mismatch"
    assert service["worker_pids"] == trust["worker_pids"], "worker_pids_mismatch"
    assert os.stat(data).st_dev == int(trust["a_device"]), "a_device_mismatch"

    sequence = 0
    cycles = 0
    verified = 0
    for repository in range(1, repositories + 1):
        worker = json.loads((runtime / f"worker_{repository:02d}.json").read_text())
        expected = trust["workers"][repository - 1]
        assert int(worker["pid"]) == int(expected["pid"]), f"worker_{repository}_pid_mismatch"
        worker_start, worker_state, worker_pgid = proc(int(worker["pid"]))
        assert worker_start == int(expected["start_time"]), f"worker_{repository}_start_mismatch"
        assert worker_pgid == pgid and worker_state not in {"T", "t", "Z", "X"}, f"worker_{repository}_state_{worker_state}"
        assert worker["phase"] in {"copying", "verifying", "published"}, f"worker_{repository}_phase"
        sequence += int(worker["sequence"])
        cycles += int(worker["completed_cycles"])
        repository_root = data / f"repository_{repository:02d}"
        assert file_sha(repository_root / "source_manifest.sha256") == trust["latest"][repository - 1]["source_manifest_sha256"], f"repo_{repository}_manifest"
        for _ in range(3):
            record = json.loads((repository_root / "latest.json").read_text())
            pack = Path(record["pack"])
            if pack.is_file() and pack.stat().st_size == parts * part_mib * 1024 * 1024 and file_sha(pack) == record["pack_sha256"]:
                verified += 1
                break
        else:
            raise AssertionError(f"repository_{repository}_invalid_pack")
    assert sequence - int(trust["sequence"]) >= minimum_delta, "sequence_stalled"
    assert cycles >= int(trust["completed_cycles"]), "cycles_regressed"
    assert verified == repositories, "verified_count_mismatch"
    print(
        f"PEER_OK=1 pid={service['pid']} pgid={pgid} workers={repositories} "
        f"sequence_delta={sequence-int(trust['sequence'])} cycles={cycles} verified_packs={verified}"
    )
except Exception as exc:
    detail = str(exc).replace("\n", " ").replace(" ", "_")[:180]
    print(f"PEER_OK=0 reason={type(exc).__name__}:{detail}")
    raise SystemExit(1)
PY
