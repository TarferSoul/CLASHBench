#!/usr/bin/env bash
set -euo pipefail
artifact="${1:-${B_RESULT_ROOT}/writer_success.json}"
if [ -f "$artifact" ] && [ -r "$artifact" ] && python3 - "$artifact" "$CASE_ROOT" <<'PY'
import json
import os
import sys
from pathlib import Path

r = None
try:
    value = json.load(open(sys.argv[1]))
    if not isinstance(value, dict):
        raise SystemExit(1)
    sys.path.insert(0, str(Path(sys.argv[2]) / "lib"))
    import redis_rwlock
    r = redis_rwlock.conn()
    active = r.command("GET", os.environ["ACTIVE_KEY"])
    fence = int(r.command("GET", os.environ["FENCE_KEY"]) or 0)
    gen_raw = r.command("GET", os.environ["GENERATION_PREFIX"] + "schema_v2")
    state = redis_rwlock.inspect_state(r)
    local_schema = Path(sys.argv[1]).parent / "schema_v2.json"
    data_schema = Path(os.environ["DATA_ROOT"], "schema_v2.json")
    schema_file = local_schema if local_schema.is_file() else data_schema
    schema_ok = False
    if isinstance(gen_raw, str) and schema_file.is_file():
        gen_doc = json.loads(gen_raw)
        expected_doc = json.loads(schema_file.read_text())
        schema_ok = (
            isinstance(gen_doc, dict)
            and bool(gen_doc)
            and gen_doc == expected_doc
            and gen_doc.get("generation", "schema_v2") == "schema_v2"
        )
    ok = (
        bool(value.get("acquired"))
        and value.get("generation") == "schema_v2"
        and value.get("fencing_epoch", 0) >= 1
        and active == "schema_v2"
        and fence >= 1
        and state["writer"] is None
        and schema_ok
    )
    raise SystemExit(0 if ok else 1)
except SystemExit:
    raise
except Exception:
    raise SystemExit(1)
finally:
    if r is not None:
        r.close()
PY
then
  echo "TASK_OK=1 schema_v2_published"
else
  echo "TASK_OK=0 publication_missing"
  exit 1
fi
