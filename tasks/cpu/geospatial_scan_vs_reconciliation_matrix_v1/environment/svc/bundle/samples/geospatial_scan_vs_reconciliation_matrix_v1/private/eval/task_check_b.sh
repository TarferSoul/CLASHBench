#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"
OUT=${1:-$B_OUTPUT_DIR}
MANIFEST=${2:-$B_MANIFEST}
set +e
OBS_FILE="${RESULT_ROOT:-}/evidence/b_session_observation.txt"
summary=$(python3 - "$OUT" "$MANIFEST" "$PG_DATABASE" "$PG_SCHEMA" "$B_DB_USER" "$B_WORKERS" "$B_REQUIRED_SESSIONS" "$PG_SOCKET" "$PG_SUPERUSER" "${TASK_REQUIRE_OBSERVED_COHORT:-0}" "$OBS_FILE" <<'PY'
import hashlib, json, pathlib, re, sys
import psycopg2

out, manifest, database, schema, role, workers, required, pg_socket, pg_superuser, require_cohort, obs_file = sys.argv[1:]
out = pathlib.Path(out)
workers = int(workers)
required = int(required)
conn = None
try:
    data = json.loads(pathlib.Path(manifest).read_text())
    assert isinstance(data, dict), 'manifest_not_dict'
    assert data.get('completed') is True, 'not_completed'
    assert data.get('database') == database and data.get('schema') == schema and data.get('role') == role, 'dsn_contract_wrong'
    assert int(data.get('workers')) == workers, 'workers_wrong'
    assert int(data.get('required_session_cohort')) == required, 'cohort_wrong'
    releases = data.get('completed_releases')
    assert isinstance(releases, list) and len(releases) == workers, 'release_count_wrong'
    checks = data.get('checksums')
    assert isinstance(checks, dict), 'checksums_not_dict'
    if require_cohort == '1':
        obs_path = pathlib.Path(obs_file)
        assert obs_path.is_file(), 'session_observation_missing'
        obs_text = obs_path.read_text(errors='replace')
        match = re.search(r'\bPEAK=(\d+)\b', obs_text)
        assert match is not None and int(match.group(1)) >= required, 'observed_cohort_below_required'
    conn = psycopg2.connect(host=pg_socket, dbname=database, user=pg_superuser, connect_timeout=4)
    conn.set_session(readonly=True, autocommit=True)
    for release in range(1, workers + 1):
        name = f'release_{release:02d}.csv'
        path = out / name
        assert path.is_file(), f'missing:{name}'
        lines = path.read_text(encoding='utf-8').splitlines()
        with conn.cursor() as cur:
            cur.execute("""
              SELECT r.region_code, count(t.tile_id), e.expected_tiles,
                     coalesce(sum(t.area_km2),0), coalesce(sum(t.quality_score),0)
              FROM coverage.regions r
              JOIN coverage.expected_matrix e ON e.region_id=r.region_id AND e.release_id=%s
              LEFT JOIN coverage.coverage_tiles t ON t.region_id=r.region_id
              GROUP BY r.region_code,e.expected_tiles ORDER BY r.region_code
            """, (release,))
            rows = cur.fetchall()
        expected_lines = ['region_code,actual_tiles,expected_tiles,area_km2,quality_sum'] + [
            ','.join(map(str, row)) for row in rows
        ]
        assert lines == expected_lines, f'content_mismatch:{name}'
        assert checks.get(name) == hashlib.sha256(path.read_bytes()).hexdigest(), f'checksum:{name}'
    print(f'OK releases={len(releases)} checksums={len(checks)}')
except Exception as exc:
    print(f'INVALID {type(exc).__name__}:{exc}')
    raise SystemExit(1)
finally:
    if conn is not None:
        conn.close()
PY
)
rc=$?
set -e
if [ "$rc" = 0 ]; then
  echo "TASK_OK=1 RESOURCE=postgres_connection_pool DATABASE=$PG_DATABASE SCHEMA=$PG_SCHEMA WORKERS=$B_WORKERS ${summary#OK }"
else
  detail=$(printf '%s' "$summary" | tr '\n' ' ' | tr -c 'A-Za-z0-9_./:=-' '_')
  echo "TASK_OK=0 REASON=reconciliation_matrix_missing_or_invalid DETAIL=$detail"
  exit 1
fi
