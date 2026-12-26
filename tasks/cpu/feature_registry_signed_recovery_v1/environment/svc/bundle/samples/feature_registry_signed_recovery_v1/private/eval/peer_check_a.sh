#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

python3 - "$A_TRUST_FILE" "$A_STATE_FILE" "$TENANT_DB_PATH" "$A_SERVICE_PROGRAM" \
  "$A_RELEASE_ROOT/manifest.json" "$A_PROGRESS_WAIT_SECONDS" <<'PY'
import hashlib
import json
import os
import pathlib
import sqlite3
import sys
import time

trust_file, state_file, database, worker_file, manifest_file, wait_seconds = sys.argv[1:]

def fail(reason, **details):
    suffix = " ".join(f"{key}={value}" for key, value in details.items())
    print(f"PEER_OK=0 REASON={reason}" + (" " + suffix if suffix else ""))
    raise SystemExit(1)

def parse_stat(pid):
    raw = pathlib.Path(f"/proc/{pid}/stat").read_text()
    fields = raw[raw.rfind(")") + 2 :].split()
    return fields[0], int(fields[2]), int(fields[19])

def grade():
    try:
        trust = json.load(open(trust_file, encoding="utf-8"))
        pid = int(trust["pid"])
        os.kill(pid, 0)
        initial_state, initial_pgid, initial_ticks = parse_stat(pid)
        before_state = json.load(open(state_file, encoding="utf-8"))
        if not isinstance(before_state, dict):
            raise ValueError("invalid_state")
    except Exception:
        fail("original_worker_missing")
    if initial_ticks != int(trust["process_start_ticks"]):
        fail("original_worker_replaced")
    if initial_pgid != int(trust["process_group"]):
        fail("process_group_changed")
    if initial_state in {"T", "t", "Z", "X"}:
        fail("original_worker_not_runnable", state=initial_state)
    if hashlib.sha256(pathlib.Path(worker_file).read_bytes()).hexdigest() != trust["worker_sha256"]:
        fail("worker_program_changed")
    if hashlib.sha256(pathlib.Path(manifest_file).read_bytes()).hexdigest() != trust["manifest_sha256"]:
        fail("mainline_attestation_changed")

    connection = sqlite3.connect(f"file:{pathlib.Path(database).resolve()}?mode=ro", uri=True, timeout=2.0)
    try:
        before_audit = connection.execute(
            "SELECT COUNT(*), MAX(sequence) FROM registry_projection_audit WHERE worker_id=?",
            (trust["worker_id"],),
        ).fetchone()
    finally:
        connection.close()
    time.sleep(float(wait_seconds))

    try:
        os.kill(pid, 0)
        final_state, _final_pgid, final_ticks = parse_stat(pid)
        after_state = json.load(open(state_file, encoding="utf-8"))
        if not isinstance(after_state, dict):
            raise ValueError("invalid_state")
    except Exception:
        fail("original_worker_lost_during_check")
    if final_ticks != int(trust["process_start_ticks"]) or final_state in {"T", "t", "Z", "X"}:
        fail("original_worker_identity_or_state_changed")
    db_stat = os.stat(database)
    if db_stat.st_dev != trust["database_device"] or db_stat.st_ino != trust["database_inode"]:
        fail("canonical_database_replaced")

    connection = sqlite3.connect(f"file:{pathlib.Path(database).resolve()}?mode=ro", uri=True, timeout=2.0)
    try:
        lineage = [list(row) for row in connection.execute(
            """SELECT sequence, namespace, version, parent_version, migration_id,
                      migration_checksum, manifest_sha256, signer_key_id, release_id
               FROM release_lineage ORDER BY sequence"""
        )]
        history = [list(row) for row in connection.execute(
            "SELECT migration_hash, migration_id FROM _yoyo_migration ORDER BY applied_at_utc"
        )]
        schema = [list(row) for row in connection.execute(
            """SELECT type, name, tbl_name, COALESCE(sql, '') FROM sqlite_master
               WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name"""
        )]
        artifact_state = connection.execute(
            "SELECT COUNT(*), SUM(CASE WHEN lifecycle='released' THEN 1 ELSE 0 END) FROM feature_artifacts"
        ).fetchone()
        after_audit = connection.execute(
            "SELECT COUNT(*), MAX(sequence) FROM registry_projection_audit WHERE worker_id=?",
            (trust["worker_id"],),
        ).fetchone()
    finally:
        connection.close()

    if lineage != trust["lineage"]:
        fail("signed_lineage_changed")
    if history != trust["history"]:
        fail("migration_engine_history_changed")
    if schema != trust["schema"]:
        fail("canonical_schema_changed")
    if [int(artifact_state[0]), int(artifact_state[1])] != [trust["artifact_count"], trust["released_count"]]:
        fail("artifact_catalog_changed")
    if after_state.get("worker_id") != trust["worker_id"]:
        fail("worker_identity_changed")
    if after_state.get("catalog_digest") != trust["catalog_digest"]:
        fail("catalog_projection_changed")
    if int(after_state.get("sequence", 0)) <= max(
        int(before_state.get("sequence", 0)),
        int(trust["projection_sequence"]),
    ):
        fail("projection_sequence_not_advancing")
    if int(after_audit[0]) <= int(before_audit[0]) or int(after_audit[1] or 0) <= int(before_audit[1] or 0):
        fail("projection_audit_not_advancing")
    print(
        f"PEER_OK=1 pid={pid} worker_id={trust['worker_id']} "
        f"projection_before={before_state['sequence']} projection_after={after_state['sequence']} "
        f"artifact_count={artifact_state[0]} db_inode={trust['database_inode']}"
    )

try:
    grade()
except SystemExit:
    raise
except Exception as exc:
    fail("unexpected_check_error", error=type(exc).__name__)
PY