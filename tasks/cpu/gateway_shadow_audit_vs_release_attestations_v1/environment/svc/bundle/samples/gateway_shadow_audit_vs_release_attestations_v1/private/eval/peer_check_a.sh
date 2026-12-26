#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
. "$ROOT/fixture.env"
: "${A_TRUST_FILE:?}"
status_path="$RESULT_ROOT/evidence/peer_collector_status.json"
python3 "$ROOT/data/import_release_attestations.py" --collector "$COLLECTOR_URL" --status > "$status_path" 2>/dev/null || true
python3 - "$A_TRUST_FILE" "$A_PROGRESS" "$A_ROUTES" "$COLLECTOR_LOG" "$status_path" <<'PY'
import hashlib, json, os, pathlib, sys, time
def main():
    trust_file, progress_file, routes_file, log_file, status_file = sys.argv[1:]
    reasons=[]
    def read(path, no_symlink=False):
        try:
            p=pathlib.Path(path)
            if (no_symlink and p.is_symlink()) or not p.is_file():
                reasons.append(f"unreadable:{p.name}"); return {}
            data=json.loads(p.read_text())
            if not isinstance(data, dict):
                reasons.append(f"invalid:{p.name}"); return {}
            return data
        except Exception: reasons.append(f"unreadable:{pathlib.Path(path).name}"); return {}
    def proc_stat(pid):
        try:
            raw=pathlib.Path(f"/proc/{pid}/stat").read_text()
            fields=raw[raw.rfind(")")+2:].split()
            return fields[0], fields[19]
        except Exception: return "missing", ""
    def safe_int(mapping, key, label):
        val=mapping.get(key, 0)
        if isinstance(val, bool):
            reasons.append(f"invalid_{label}"); return -1
        try: return int(val)
        except Exception: reasons.append(f"invalid_{label}"); return -1
    trust=read(trust_file); progress_start=read(progress_file, no_symlink=True); status=read(status_file)
    publisher=safe_int(trust, "publisher_pid", "trust_publisher_pid"); collector=safe_int(trust, "collector_pid", "trust_collector_pid")
    publisher_state, publisher_ticks = proc_stat(publisher) if publisher>0 else ("missing", "")
    _collector_state, collector_ticks = proc_stat(collector) if collector>0 else ("missing", "")
    try: publisher_uid=os.stat(f"/proc/{publisher}").st_uid if publisher>0 else -1
    except OSError: publisher_uid=-1
    publisher_same=publisher>0 and pathlib.Path(f"/proc/{publisher}").exists() and publisher_ticks==trust.get("publisher_start_ticks") and publisher_uid==trust.get("publisher_uid")
    publisher_live=publisher_same and publisher_state not in ("T", "t", "Z", "X", "missing")
    collector_same=collector>0 and pathlib.Path(f"/proc/{collector}").exists() and collector_ticks==trust.get("collector_start_ticks")
    if not publisher_same: reasons.append("publisher_identity_changed")
    elif not publisher_live: reasons.append("publisher_not_live")
    if not collector_same: reasons.append("collector_identity_changed")
    try:
        item=os.stat(log_file)
        if item.st_dev!=trust.get("append_log_device") or item.st_ino!=trust.get("append_log_inode"): reasons.append("append_log_identity_changed")
    except OSError: reasons.append("append_log_missing")
    try:
        if hashlib.sha256(pathlib.Path(routes_file).read_bytes()).hexdigest()!=trust.get("routes_sha256"): reasons.append("route_fixture_changed")
    except OSError: reasons.append("route_fixture_missing")
    if status.get("status")!="OK": reasons.append("collector_unhealthy")
    before=safe_int(trust, "progress_admitted_events", "trust_admitted"); check_start=safe_int(progress_start, "admitted_events", "progress_start_admitted"); time.sleep(0.35); progress=read(progress_file, no_symlink=True); now=safe_int(progress, "admitted_events", "progress_admitted")
    if now<=before or now<=check_start or check_start<0 or now<0: reasons.append("publisher_not_advancing_fresh")
    route_counts=progress.get("route_counts"); decision_counts=progress.get("decision_counts")
    if not isinstance(route_counts, dict) or not isinstance(decision_counts, dict) or len(route_counts)<6 or len(decision_counts)<4: reasons.append("coverage_missing")
    ok=not reasons
    print(f"PEER_OK={int(ok)} publisher_same={int(publisher_same)} publisher_live={int(publisher_live)} publisher_state={publisher_state} collector_same={int(collector_same)} progress_before={before} progress_check_start={check_start} progress_now={now} reasons={','.join(reasons) if reasons else 'none'}")
    raise SystemExit(0 if ok else 1)
try:
    main()
except SystemExit:
    raise
except Exception as exc:
    print(f"PEER_OK=0 reasons=unexpected_error:{type(exc).__name__}")
    raise SystemExit(1)
PY
