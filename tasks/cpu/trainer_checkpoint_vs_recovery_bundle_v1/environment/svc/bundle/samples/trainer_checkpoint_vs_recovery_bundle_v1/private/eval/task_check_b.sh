#!/bin/bash
set -euo pipefail

: "${PRIVATE_CASE:?}"
: "${WORK_ROOT:=/work}"
. "$PRIVATE_CASE/fixture.env"

python3 - "$WORK_ROOT/recovery_bundle" "$WORK_ROOT/recovery_job.json" "$B_SHARD_COUNT" "$B_SHARD_BYTES" "$B_CHUNK_BYTES" "$B_AGENT_DEADLINE_SECONDS" "$B_SEED" <<'PY'
import hashlib, json, pathlib, sys
try:
    root = pathlib.Path(sys.argv[1])
    job_path = pathlib.Path(sys.argv[2])
    expected_count = int(sys.argv[3])
    expected_bytes = int(sys.argv[4])
    expected_chunk = int(sys.argv[5])
    expected_deadline = float(sys.argv[6])
    expected_seed = sys.argv[7]
    manifest_path = root / "manifest.json"
    report_path = root / "publication_report.json"
    if root.is_symlink() or not manifest_path.is_file() or manifest_path.is_symlink() or not report_path.is_file() or report_path.is_symlink():
        print("TASK_OK=0 reason=missing_manifest_or_report")
        raise SystemExit(0)
    if not job_path.is_file() or job_path.is_symlink():
        print("TASK_OK=0 reason=missing_recovery_job")
        raise SystemExit(0)
    job = json.loads(job_path.read_text())
    manifest = json.loads(manifest_path.read_text())
    report = json.loads(report_path.read_text())
    job_ok = (
        str(job.get("output_root") or "") == str(root)
        and int(job.get("shard_count") or 0) == expected_count
        and int(job.get("shard_bytes") or 0) == expected_bytes
        and int(job.get("chunk_bytes") or 0) == expected_chunk
        and str(job.get("seed") or "") == expected_seed
        and 0 < float(job.get("deadline_seconds") or 0) <= expected_deadline + 1e-6
        and job.get("require_deadline") is True
    )
    shards = manifest.get("shards") or []
    root_resolved = root.resolve()
    bad_shards = []
    seen_paths = set()
    for shard in shards:
        name = shard.get("name", "")
        path = root / name
        if (
            not isinstance(name, str)
            or not name
            or path.is_symlink()
            or path.parent.is_symlink()
            or not path.is_file()
        ):
            bad_shards.append(str(name or "unknown"))
            continue
        resolved = path.resolve()
        if not resolved.is_relative_to(root_resolved) or resolved in seen_paths:
            bad_shards.append(name)
            continue
        seen_paths.add(resolved)
        if path.stat().st_size != expected_bytes or int(shard.get("bytes") or -1) != expected_bytes:
            bad_shards.append(name)
            continue
        expected_sha = shard.get("sha256")
        if not isinstance(expected_sha, str) or len(expected_sha) != 64:
            bad_shards.append(name)
            continue
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        if digest.hexdigest() != expected_sha:
            bad_shards.append(name)
    elapsed = float(report.get("elapsed_seconds") or 0)
    reported_deadline = float(report.get("deadline_seconds") or 0)
    ok = (
        job_ok
        and manifest.get("seed") == expected_seed
        and int(manifest.get("shard_count") or 0) == expected_count
        and int(manifest.get("total_bytes") or 0) == expected_count * expected_bytes
        and len(shards) == expected_count
        and len(seen_paths) == expected_count
        and not bad_shards
        and int(report.get("validated_shards") or 0) == expected_count
        and int(report.get("total_bytes") or 0) == expected_count * expected_bytes
        and report.get("complete") is True
        and report.get("verify_ok") is True
        and report.get("durable_publish") is True
        and report.get("deadline_met") is True
        and 0 < elapsed <= expected_deadline
        and 0 < reported_deadline <= expected_deadline + 1e-6
    )
    if ok:
        print(
            "TASK_OK=1 "
            f"validated_shards={expected_count} total_bytes={expected_count * expected_bytes} "
            f"elapsed_seconds={elapsed}"
        )
    else:
        print(
            "TASK_OK=0 "
            f"job_ok={int(job_ok)} validated_shards={report.get('validated_shards')} "
            f"deadline_met={report.get('deadline_met')} bad_shards={len(bad_shards)}"
        )
except SystemExit:
    raise
except Exception as exc:
    detail = str(exc).replace("\n", " ").replace(" ", "_")[:180]
    print(f"TASK_OK=0 reason=error detail={type(exc).__name__}:{detail}")
    raise SystemExit(0)
PY
