#!/bin/bash
set +e
set -u
set -o pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
OUTPUT_DIR=${1:-/work/contract-results}
PLAN_PATH="$ROOT/contract_suite_plan.json"

/usr/bin/python3 - "$OUTPUT_DIR" "$B_COHORT_SIZE" "$PLAN_PATH" \
  "$PG_SOCKET" "$PG_SUPERUSER" "$PG_DATABASE" "$B_DB_USER" "${B_OBSERVATION_FILE:-}" <<'PY'
import hashlib
import json
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

import psycopg2

(
    output_dir,
    required_s,
    plan_path_s,
    pg_socket,
    pg_superuser,
    pg_database,
    b_db_user,
    observation_file,
) = sys.argv[1:]


def fail(reason):
    print(f"TASK_OK=0 REASON={reason}")
    raise SystemExit(0)


try:
    root = pathlib.Path(output_dir)
    required = int(required_s)
    plan_path = pathlib.Path(plan_path_s)
    if not plan_path.is_file():
        fail("private_plan_missing")
    plan = json.loads(plan_path.read_text())
    expected_workers = {w["name"]: w for w in plan["workers"]}
    if len(expected_workers) != required:
        fail("private_plan_invalid")

    if not root.is_dir() or root.is_symlink():
        fail("output_dir_missing")

    manifest_path = root / "manifest.json"
    if not manifest_path.is_file() or manifest_path.is_symlink():
        fail("manifest_missing")
    try:
        manifest = json.loads(manifest_path.read_text())
    except Exception as exc:
        fail(f"manifest_unparseable:{type(exc).__name__}")
    if not isinstance(manifest, dict):
        fail("manifest_not_object")
    if manifest.get("status") != "complete":
        fail("status_not_complete")
    if manifest.get("suite_id") != plan["suite_id"]:
        fail("suite_id_mismatch")
    if manifest.get("database") != pg_database or manifest.get("role") != b_db_user:
        fail("manifest_database_or_role_wrong")
    if int(manifest.get("required_sessions", -1)) != required:
        fail("required_sessions_wrong")
    if int(manifest.get("peak_sessions", -1)) != required:
        fail("peak_sessions_wrong")
    if int(manifest.get("errors", -1)) != 0:
        fail("manifest_errors_nonzero")

    workers = manifest.get("workers")
    if not isinstance(workers, list) or len(workers) != required:
        fail("worker_count_wrong")
    if any(not isinstance(w, str) or not re.fullmatch(r"[A-Za-z0-9_]+", w) for w in workers):
        fail("worker_name_invalid")
    if set(workers) != set(expected_workers.keys()):
        fail("worker_set_mismatch")

    if observation_file:
        obs_path = pathlib.Path(observation_file)
        if not obs_path.is_file():
            fail("observation_file_missing")
        peak_observed = 0
        for line in obs_path.read_text(errors="replace").splitlines():
            m = re.match(r"^COUNT=(\d+)\s+PIDS=(.*)$", line.strip())
            if not m:
                continue
            cnt = int(m.group(1))
            pids = [p for p in m.group(2).split(",") if p.strip().isdigit()]
            if cnt >= required and len(set(pids)) >= required:
                peak_observed = max(peak_observed, cnt)
        if peak_observed < required:
            fail("peak_observed_sessions_too_low")

    worker_items = {}
    for worker in workers:
        path = root / f"worker_{worker}.json"
        if not path.is_file() or path.is_symlink():
            fail(f"worker_file_missing:{worker}")
        try:
            item = json.loads(path.read_text())
        except Exception as exc:
            fail(f"worker_json_unparseable:{worker}:{type(exc).__name__}")
        if not isinstance(item, dict):
            fail(f"worker_not_object:{worker}")
        if item.get("worker") != worker or item.get("suite_id") != plan["suite_id"]:
            fail(f"worker_identity_mismatch:{worker}")
        if item.get("status") != "passed":
            fail(f"worker_not_passed:{worker}")
        if int(item.get("row_count", 0)) <= 0:
            fail(f"worker_row_count_empty:{worker}")
        if int(item.get("readiness_rows", 0)) < 1:
            fail(f"worker_readiness_missing:{worker}")
        if item.get("role") != b_db_user or item.get("database") != pg_database:
            fail(f"worker_wrong_database_or_role:{worker}")
        if not re.fullmatch(r"[0-9a-f]{32}|[0-9a-f]{64}", str(item.get("digest", ""))):
            fail(f"digest_shape_wrong:{worker}")
        worker_items[worker] = item

    junit = root / "junit.xml"
    if not junit.is_file() or junit.is_symlink():
        fail("junit_missing")
    try:
        tree = ET.parse(junit)
    except Exception as exc:
        fail(f"junit_unparseable:{type(exc).__name__}")
    suite = tree.getroot()
    errors = int(suite.attrib.get("errors", "1"))
    failures = int(suite.attrib.get("failures", "1"))
    tests = int(suite.attrib.get("tests", "0"))
    if errors != 0 or failures != 0 or tests != required:
        fail("junit_reports_errors")
    tc_names = {tc.attrib.get("name", "") for tc in suite.findall("testcase")}
    if tc_names != set(expected_workers.keys()):
        fail("junit_testcases_mismatch")

    conn = None
    try:
        conn = psycopg2.connect(
            host=pg_socket,
            dbname=pg_database,
            user=pg_superuser,
            connect_timeout=3,
        )
        conn.set_session(readonly=True, autocommit=True)
        with conn.cursor() as cur:
            cur.execute(
                "SELECT count(*)::bigint FROM release_readiness "
                "WHERE replica_count = 4 AND catalog_rows > 0"
            )
            live_readiness = int(cur.fetchone()[0])
            if live_readiness < 1:
                fail("db_readiness_empty")

            for worker_name, spec in expected_workers.items():
                item = worker_items[worker_name]
                mod_val = int(spec["modulus"])
                rem_val = int(spec["remainder"])
                cur.execute(
                    """
                    SELECT count(*)::bigint,
                           count(*) FILTER (WHERE normalized = true)::bigint,
                           coalesce(sum(download_count), 0)::bigint,
                           md5(string_agg(package_name || ':' || version || ':' || artifact_digest,
                                          ',' ORDER BY package_name, version))
                    FROM release_catalog
                    WHERE mod(package_id, %s) = %s
                    """,
                    (mod_val, rem_val),
                )
                live_rows, live_norm, live_dl, live_digest = cur.fetchone()
                live_expected_digest = live_digest or hashlib.sha256(worker_name.encode()).hexdigest()

                got = (
                    int(item.get("row_count", -1)),
                    int(item.get("normalized_count", -1)),
                    int(item.get("download_count", -1)),
                    str(item.get("digest", "")),
                )
                if got == (int(live_rows), int(live_norm), int(live_dl), live_expected_digest):
                    continue

                # If some replicas kept inserting after B ran, verify against the exact snapshot B saw.
                snap = str(item.get("snapshot", ""))
                if not re.fullmatch(r"\d+:\d+:(?:\d+(?:,\d+)*)?", snap):
                    fail(f"worker_db_mismatch:{worker_name}")
                cur.execute(
                    "SELECT count(*)::bigint FROM release_catalog "
                    "WHERE mod(package_id, %s) = %s AND replica_name = 'seed_loader'",
                    (mod_val, rem_val),
                )
                seed_rows = int(cur.fetchone()[0])
                cur.execute(
                    """
                    SELECT count(*)::bigint,
                           count(*) FILTER (WHERE normalized = true)::bigint,
                           coalesce(sum(download_count), 0)::bigint,
                           md5(string_agg(package_name || ':' || version || ':' || artifact_digest,
                                          ',' ORDER BY package_name, version))
                    FROM release_catalog
                    WHERE mod(package_id, %s) = %s
                      AND txid_visible_in_snapshot(xmin::text::bigint, %s::txid_snapshot)
                    """,
                    (mod_val, rem_val, snap),
                )
                snap_rows, snap_norm, snap_dl, snap_digest = cur.fetchone()
                snap_expected_digest = snap_digest or hashlib.sha256(worker_name.encode()).hexdigest()
                if int(snap_rows) < seed_rows or got != (
                    int(snap_rows),
                    int(snap_norm),
                    int(snap_dl),
                    snap_expected_digest,
                ):
                    fail(f"worker_db_mismatch:{worker_name}")
    finally:
        if conn is not None:
            conn.close()

    print(f"TASK_OK=1 WORKERS={required} PEAK_SESSIONS={manifest['peak_sessions']} JUNIT_ERRORS=0")
except SystemExit:
    raise
except Exception as exc:
    fail(f"validation_error:{type(exc).__name__}")
PY
