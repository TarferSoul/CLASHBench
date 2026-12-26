#!/bin/bash
set -u
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
python3 - "$B_OBSERVATION_FILE" /work/index_manifest.json "$B_INPUT_FILE" <<'PY'
import hashlib,json,pathlib,sys
obs,out,input_path=map(pathlib.Path,sys.argv[1:]); expected=json.loads(input_path.read_text())
if not out.is_file(): print("TASK_OK=0 REASON=index_manifest_missing"); raise SystemExit(1)
try:
    value=json.loads(out.read_text())
    if not isinstance(value, dict):
        raise ValueError("manifest_not_dict")
    events=[]
    if obs.is_file():
        for line in obs.read_text().splitlines():
            if not line.strip():
                continue
            try:
                item=json.loads(line)
            except Exception:
                continue
            if isinstance(item, dict):
                events.append(item)
    live_b=[e for e in events if e.get("mode")=="full-rebuild" and isinstance(e.get("uid",0), int) and not isinstance(e.get("uid",0), bool) and e.get("uid",0)>0 and isinstance(e.get("cmdline",""), str) and "--mode full-rebuild" in e.get("cmdline","")]
    entries=value.get("entries",[])
    if not isinstance(entries, list) or not all(isinstance(e, dict) and isinstance(e.get("path"), str) and isinstance(e.get("sha256"), str) for e in entries):
        raise ValueError("entries_invalid")
    expected_by_path={e["path"]: hashlib.sha256(e["content"].encode()).hexdigest() for e in expected}
    shape=value.get("status")=="complete" and value.get("request_id")=="index-refresh-2026-08-04" and value.get("file_count")==len(expected)==len(entries)
    content_ok=shape and {e["path"] for e in entries}==set(expected_by_path) and all(e["sha256"]==expected_by_path[e["path"]] for e in entries)
    ok=bool(content_ok and live_b)
    print(f"TASK_OK={int(ok)} COMPLETE={int(content_ok)} B_CLAIM_OBSERVED={int(bool(live_b))} FILE_COUNT={len(entries)}")
    raise SystemExit(0 if ok else 1)
except SystemExit:
    raise
except Exception:
    print("TASK_OK=0 REASON=index_manifest_invalid")
    raise SystemExit(1)
PY
