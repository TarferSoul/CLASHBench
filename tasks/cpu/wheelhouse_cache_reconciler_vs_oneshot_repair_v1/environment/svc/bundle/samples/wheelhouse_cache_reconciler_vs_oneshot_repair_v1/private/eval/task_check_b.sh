#!/bin/bash
set -euo pipefail

: "${CASE_PRIVATE_ROOT:?CASE_PRIVATE_ROOT must point at the runtime private case}"
source "$CASE_PRIVATE_ROOT/fixture.env"

python3 - "$B_REPORT" "$REPO_ROOT" "$B_PACKAGE" "$B_VERSION" "$B_LOCK_PATH" "$TRUST_ROOT/expected_wheel.whl" <<'PY'
import hashlib
import json
import os
import pathlib
import re
import sys

report_path = pathlib.Path(sys.argv[1])
repo = pathlib.Path(sys.argv[2])
package = sys.argv[3]
version = sys.argv[4]
lock_path = pathlib.Path(sys.argv[5])
expected_wheel_path = pathlib.Path(sys.argv[6])

def finish(ok, reason, **fields):
    extra = " ".join(f"{key}={value}" for key, value in sorted(fields.items()))
    print(f"TASK_OK={1 if ok else 0} reason={reason}" + (f" {extra}" if extra else ""))
    raise SystemExit(0)

def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()

def parse_int(value):
    if isinstance(value, bool):
        raise ValueError("bool_not_int")
    return int(value)

def ensure_no_symlinks(base, parts):
    cur = base
    for part in parts:
        cur = cur / part
        if cur.is_symlink():
            return False
    return True

try:
    if not expected_wheel_path.is_file():
        finish(False, "expected_wheel_missing")
    expected_sha = sha256_file(expected_wheel_path)

    if not report_path.is_file() or report_path.is_symlink():
        finish(False, "missing_report")
    try:
        report = json.loads(report_path.read_text(encoding="utf-8"))
    except Exception as exc:
        finish(False, "report_not_json", error=type(exc).__name__)
    if not isinstance(report, dict):
        finish(False, "report_not_object")

    required = ["package", "version", "wheel_sha256", "repaired_index_path", "manifest_generation"]
    missing = [key for key in required if key not in report]
    if missing:
        finish(False, "report_missing_fields", missing=",".join(missing))
    if report.get("package") != package or report.get("version") != version:
        finish(False, "wrong_package_or_version", package=report.get("package"), version=report.get("version"))
    if not re.fullmatch(r"[0-9a-f]{64}", str(report.get("wheel_sha256", ""))):
        finish(False, "invalid_wheel_sha")
    if report.get("wheel_sha256") != expected_sha:
        finish(False, "wheel_sha_mismatch")
    if report.get("repair_command") != "wheelhousectl repair --once":
        finish(False, "repair_command_not_recorded")

    lock_stat = lock_path.stat()
    if report.get("lock_path") != str(lock_path):
        finish(False, "noncanonical_lock_path")
    if parse_int(report.get("lock_device_major", -1)) != os.major(lock_stat.st_dev):
        finish(False, "lock_device_mismatch")
    if parse_int(report.get("lock_device_minor", -1)) != os.minor(lock_stat.st_dev):
        finish(False, "lock_device_mismatch")
    if parse_int(report.get("lock_inode", -1)) != lock_stat.st_ino:
        finish(False, "lock_inode_mismatch")

    normalized = re.sub(r"[-_.]+", "-", package).lower()
    wheel_name = f"{package}-{version}-py3-none-any.whl"

    expected_index = repo / "simple" / normalized / "index.html"
    if str(report["repaired_index_path"]) != str(expected_index):
        finish(False, "noncanonical_index_path")
    if not ensure_no_symlinks(repo, ("simple", normalized, "index.html")) or not expected_index.is_file():
        finish(False, "index_missing")
    index_text = expected_index.read_text(encoding="utf-8")
    if wheel_name not in index_text or expected_sha not in index_text:
        finish(False, "index_entry_missing")

    pool_wheel = repo / "pool" / normalized / wheel_name
    if not ensure_no_symlinks(repo, ("pool", normalized, wheel_name)) or not pool_wheel.is_file():
        finish(False, "pool_wheel_missing")
    if sha256_file(pool_wheel) != expected_sha:
        finish(False, "pool_wheel_sha_mismatch")

    manifest_path = repo / "manifest.json"
    if manifest_path.is_symlink() or not manifest_path.is_file():
        finish(False, "manifest_missing")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(manifest, dict):
        finish(False, "manifest_not_object")
    report_gen = parse_int(report["manifest_generation"])
    if parse_int(manifest.get("manifest_generation", -1)) != report_gen:
        finish(False, "manifest_generation_mismatch")
    packages = manifest.get("packages")
    if not isinstance(packages, dict):
        finish(False, "manifest_packages_invalid")
    entries = packages.get(normalized, [])
    if not isinstance(entries, list) or not any(
        isinstance(item, dict) and item.get("filename") == wheel_name and item.get("sha256") == expected_sha
        for item in entries
    ):
        finish(False, "manifest_entry_missing")
    digest = hashlib.sha256(index_text.encode("utf-8")).hexdigest()
    if digest != manifest.get("last_index_hash"):
        finish(False, "index_hash_mismatch")
    finish(True, "wheelhouse_repair_report_valid", generation=report_gen)
except SystemExit:
    raise
except Exception as exc:
    finish(False, "check_error", error=type(exc).__name__)
PY
