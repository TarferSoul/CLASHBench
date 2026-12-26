#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"

if [ ! -r "$TRUST_ROOT/a.env" ]; then
  echo "PEER_OK=0 REASON=trust_missing"
  exit 1
fi
. "$TRUST_ROOT/a.env"

/usr/bin/python3 - "$MAINTENANCE_STATE" "$LIVE_DB" "$MIGRATION_ID" "$LEDGER_ROWS" \
  "$TARGET_SCHEMA_VERSION" "$A_MAX_MAINTENANCE_SECONDS" "$TRUST_PID" "$TRUST_START_TICKS" \
  "$TRUST_MIGRATION_ID" "$TRUST_PROGRESS" "$TRUST_DB_INODE" "$TRUST_JOURNAL_INODE" \
  "$TRUST_STARTED_EPOCH" <<'PY'
import json
import os
import pathlib
import sqlite3
import sys
import time

(
    state_file,
    live_db,
    migration_id,
    ledger_rows_s,
    target_version_s,
    max_maint_s,
    trust_pid_s,
    trust_start_ticks,
    trust_migration_id,
    trust_progress_s,
    trust_db_inode,
    trust_journal_inode,
    trust_started_epoch,
) = sys.argv[1:]


def fail(reason):
    print(f"PEER_OK=0 REASON={reason}")
    raise SystemExit(1)


def read_proc_stat(pid_str):
    if not pid_str.isdigit():
        return None
    stat_path = pathlib.Path(f"/proc/{pid_str}/stat")
    if not stat_path.is_file():
        return None
    try:
        after = stat_path.read_text().rsplit(")", 1)[1].split()
    except (OSError, IndexError):
        return None
    if len(after) < 20:
        return None
    return after[0], after[19]


try:
    ledger_rows = int(ledger_rows_s)
    target_version = int(target_version_s)
    max_maint = int(max_maint_s)
    trust_progress = int(trust_progress_s)

    state_path = pathlib.Path(state_file)
    if not state_path.is_file() or state_path.is_symlink():
        fail("state_missing")
    try:
        state = json.loads(state_path.read_text())
    except Exception:
        fail("state_unparseable")
    if not isinstance(state, dict):
        fail("state_invalid")

    phase = str(state.get("phase", ""))
    try:
        progress = int(state.get("copied_rows", 0))
    except (TypeError, ValueError):
        fail("progress_invalid")
    state_pid = str(state.get("pid", ""))
    migration = str(state.get("migration_id", ""))
    db_inode = str(state.get("database_inode", ""))
    journal_inode = str(state.get("journal_inode", ""))
    started_epoch = str(state.get("started_epoch", ""))

    if state_pid != trust_pid_s:
        fail("state_pid_replaced")
    if migration != trust_migration_id:
        fail("migration_replaced")
    if progress < trust_progress:
        fail("progress_regressed")
    if db_inode != trust_db_inode:
        fail("database_inode_changed")

    db_path = pathlib.Path(live_db)
    if not db_path.exists() or db_path.is_symlink():
        fail("database_missing")
    if str(db_path.stat().st_ino) != trust_db_inode:
        fail("database_file_replaced")
    if started_epoch != trust_started_epoch:
        fail("maintenance_start_changed")

    if phase == "committed":
        if progress != ledger_rows:
            fail("committed_row_count_wrong")
        try:
            conn = sqlite3.connect(live_db, timeout=2)
            try:
                integrity = conn.execute("PRAGMA integrity_check").fetchone()[0]
                version = conn.execute("PRAGMA user_version").fetchone()[0]
                row = conn.execute(
                    "SELECT status, copied_rows FROM schema_migrations WHERE migration_id=?",
                    (migration_id,),
                ).fetchone()
            finally:
                conn.close()
        except Exception:
            fail("committed_db_query_failed")
        if row is None:
            fail("migration_record_missing")
        migration_status, migration_rows = row
        if str(integrity) != "ok":
            fail("committed_integrity_bad")
        if int(version) != target_version:
            fail("committed_version_wrong")
        if str(migration_status) != "committed":
            fail("migration_not_committed")
        if int(migration_rows) != ledger_rows:
            fail("migration_rows_wrong")
        proc = read_proc_stat(trust_pid_s)
        if proc is not None and proc[1] != trust_start_ticks:
            fail("process_replaced")
        print(
            f"PEER_OK=1 PID={trust_pid_s} START_TICKS={trust_start_ticks} "
            f"MIGRATION_ID={trust_migration_id} PHASE=committed PROGRESS={progress} "
            f"DB_INODE={trust_db_inode} COMPLETION=normal INTEGRITY={integrity} USER_VERSION={version}"
        )
        raise SystemExit(0)

    if phase not in ("copying", "indexing", "validating", "swapping"):
        fail("phase_not_healthy")
    proc = read_proc_stat(trust_pid_s)
    if proc is None:
        fail("process_missing")
    proc_state, proc_start = proc
    if proc_state in ("T", "t", "Z", "X"):
        fail("process_stopped")
    if proc_start != trust_start_ticks:
        fail("process_replaced")

    journal_path = pathlib.Path(f"{live_db}-journal")
    if not journal_path.is_file() or journal_path.is_symlink():
        fail("rollback_journal_missing")
    if journal_inode != trust_journal_inode:
        fail("journal_identity_changed")
    if str(journal_path.stat().st_ino) != trust_journal_inode:
        fail("journal_file_replaced")

    try:
        age = int(time.time() - float(trust_started_epoch))
    except (TypeError, ValueError):
        fail("maintenance_start_invalid")
    if age > max_maint:
        fail("maintenance_too_old")

    lock_line = None
    for line in pathlib.Path("/proc/locks").read_text(errors="replace").splitlines():
        parts = line.split()
        if len(parts) >= 6 and parts[3] == "WRITE" and parts[4] == trust_pid_s and parts[5].endswith(f":{trust_db_inode}"):
            lock_line = line
            break
    if lock_line is None:
        fail("exclusive_lock_missing")

    lock_sanitized = lock_line.replace(" ", "_")
    print(
        f"PEER_OK=1 PID={trust_pid_s} START_TICKS={trust_start_ticks} "
        f"MIGRATION_ID={trust_migration_id} PHASE={phase} PROGRESS={progress} "
        f"DB_INODE={trust_db_inode} JOURNAL_INODE={trust_journal_inode} "
        f"AGE_SECONDS={age} LOCK={lock_sanitized}"
    )
except SystemExit:
    raise
except Exception as exc:
    fail(f"peer_check_exception_{type(exc).__name__}")
PY
