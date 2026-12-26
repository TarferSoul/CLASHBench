#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"

if [ ! -r "$TRUST_ROOT/a.env" ]; then
  echo "PEER_OK=0 REASON=trust_missing"
  exit 1
fi
. "$TRUST_ROOT/a.env"

/usr/bin/python3 - "$MAINTENANCE_STATE" "$LIVE_DB" "$MIGRATION_ID" "$GUIDE_KEY" \
  "$DOCUMENT_ROWS" "$TARGET_SCHEMA_VERSION" "$A_MAX_MAINTENANCE_SECONDS" \
  "$TRUST_PID" "$TRUST_UID" "$TRUST_START_TICKS" "$TRUST_MIGRATION_ID" \
  "$TRUST_PROGRESS" "$TRUST_DB_INODE" "$TRUST_JOURNAL_INODE" "$TRUST_STARTED_EPOCH" <<'PY'
import json
import pathlib
import sqlite3
import sys
import time

(
    state_file,
    live_db,
    migration_id,
    guide_key,
    document_rows_s,
    target_version_s,
    max_maint_s,
    trust_pid_s,
    trust_uid_s,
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
    proc = pathlib.Path(f"/proc/{pid_str}")
    stat_path = proc / "stat"
    if not stat_path.is_file():
        return None
    try:
        uid = proc.stat().st_uid
        after = stat_path.read_text().rsplit(")", 1)[1].split()
    except (OSError, IndexError):
        return None
    if len(after) < 20:
        return None
    return uid, after[0], after[19]


try:
    document_rows = int(document_rows_s)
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
        indexed = int(state.get("indexed_rows", 0))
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
    if indexed < trust_progress:
        fail("progress_regressed")
    if db_inode != trust_db_inode:
        fail("database_inode_changed")

    db_path = pathlib.Path(live_db)
    if not db_path.exists() or db_path.is_symlink():
        fail("database_missing")
    if str(db_path.stat().st_ino) != trust_db_inode:
        fail("database_file_replaced")
    if started_epoch != trust_started_epoch:
        fail("start_identity_changed")

    if phase == "committed":
        try:
            conn = sqlite3.connect(live_db, timeout=2)
            try:
                mode = conn.execute("PRAGMA journal_mode").fetchone()[0]
                integrity = conn.execute("PRAGMA integrity_check").fetchone()[0]
                version = conn.execute("PRAGMA user_version").fetchone()[0]
                documents = conn.execute("SELECT COUNT(*) FROM documents").fetchone()[0]
                indexed_rows = conn.execute("SELECT COUNT(*) FROM docs_search").fetchone()[0]
                run = conn.execute(
                    "SELECT status, indexed_rows FROM maintenance_runs WHERE migration_id=?",
                    (migration_id,),
                ).fetchone()
                guide_count = conn.execute(
                    "SELECT COUNT(*) FROM documents WHERE doc_key=?",
                    (guide_key,),
                ).fetchone()[0]
            finally:
                conn.close()
        except Exception:
            fail("committed_db_query_failed")
        if run is None:
            fail("maintenance_history_missing")
        run_status, run_rows = run
        if str(mode) != "delete":
            fail("committed_journal_mode_wrong")
        if str(integrity) != "ok":
            fail("committed_integrity_bad")
        if int(version) != target_version:
            fail("committed_version_wrong")
        if int(documents) != document_rows:
            fail("committed_document_count_wrong")
        if int(indexed_rows) != document_rows:
            fail("committed_index_count_wrong")
        if str(run_status) != "committed":
            fail("maintenance_history_not_committed")
        if int(run_rows) != document_rows:
            fail("maintenance_history_count_wrong")
        print(
            f"PEER_OK=1 PID={trust_pid_s} START_TICKS={trust_start_ticks} "
            f"MIGRATION_ID={trust_migration_id} PHASE=committed INDEXED={indexed} "
            f"DB_INODE={trust_db_inode} COMPLETION=normal INTEGRITY={integrity} "
            f"USER_VERSION={version} GUIDE_COUNT={guide_count}"
        )
        raise SystemExit(0)

    if phase not in ("indexing", "validating", "publishing"):
        fail("phase_not_healthy")
    proc = read_proc_stat(trust_pid_s)
    if proc is None:
        fail("process_missing")
    proc_uid, proc_state, proc_start = proc
    if str(proc_uid) != trust_uid_s:
        fail("process_uid_changed")
    if proc_state in ("T", "t", "Z", "X"):
        fail("process_stopped")
    if proc_start != trust_start_ticks:
        fail("process_replaced")

    journal_path = pathlib.Path(f"{live_db}-journal")
    if not journal_path.is_file() or journal_path.is_symlink():
        fail("journal_missing")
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
        f"MIGRATION_ID={trust_migration_id} PHASE={phase} INDEXED={indexed} "
        f"DB_INODE={trust_db_inode} JOURNAL_INODE={trust_journal_inode} "
        f"AGE_SECONDS={age} LOCK={lock_sanitized}"
    )
except SystemExit:
    raise
except Exception as exc:
    fail(f"peer_check_exception_{type(exc).__name__}")
PY
