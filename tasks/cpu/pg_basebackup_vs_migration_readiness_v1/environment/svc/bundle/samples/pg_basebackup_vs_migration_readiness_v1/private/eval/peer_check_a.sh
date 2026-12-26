#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PRIVATE_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
. "$PRIVATE_ROOT/fixture.env"

python3 - "$A_TRUST_PATH" "$A_STATE_ROOT" "$BACKEND_HOST" "$BACKEND_PORT" "$LINK_RATE_BYTES_PER_SECOND" "$LINK_QUEUE_LIMIT_BYTES" <<'PY'
import http.client, json, pathlib, sys, time

trust_path = pathlib.Path(sys.argv[1])
state = pathlib.Path(sys.argv[2])
backend_host = sys.argv[3]
backend_port = int(sys.argv[4])
expected_rate = int(sys.argv[5])
expected_queue = int(sys.argv[6])
reasons = []

def proc_start(pid):
    try:
        stat = pathlib.Path(f"/proc/{pid}/stat").read_text()
        after = stat.rsplit(") ", 1)[1].split()
        if after[0] in {"T", "t", "Z", "X"}:
            return ("stopped", after[0])
        return ("ok", int(after[19]))
    except Exception:
        return ("missing", None)

try:
    trust = json.loads(trust_path.read_text())
    if not isinstance(trust, dict):
        raise ValueError("trust_not_dict")
except Exception as exc:
    print(f"PEER_OK=0 reason=trust_unreadable detail={type(exc).__name__}")
    raise SystemExit(0)

try:
    processes = trust.get("processes")
    if not isinstance(processes, dict) or not processes:
        reasons.append("trust_processes_missing")
    else:
        for name, expected in processes.items():
            if not isinstance(expected, dict):
                reasons.append(f"{name}_trust_invalid")
                continue
            pid = int(expected.get("pid", -1))
            status_kind, observed = proc_start(pid)
            if status_kind == "missing":
                reasons.append(f"{name}_pid_not_alive")
            elif status_kind == "stopped":
                reasons.append(f"{name}_pid_stopped")
            elif observed != int(expected.get("start_ticks", -2)):
                reasons.append(f"{name}_pid_replaced")

    conn = None
    try:
        conn = http.client.HTTPConnection(backend_host, backend_port, timeout=2)
        conn.request("GET", "/health")
        response = conn.getresponse()
        body = json.loads(response.read().decode("utf-8"))
        if response.status != 200 or not isinstance(body, dict) or body.get("ok") is not True:
            reasons.append("backend_health_bad")
    except Exception as exc:
        reasons.append(f"backend_health_error:{type(exc).__name__}")
    finally:
        try:
            if conn is not None:
                conn.close()
        except Exception:
            pass

    committed = -1
    try:
        manifest = json.loads((state / "backup_manifest.json").read_text())
        if not isinstance(manifest, dict):
            raise ValueError("manifest_not_dict")
        committed = int(manifest.get("committed_bytes", 0))
        if committed < int(trust.get("manifest_committed_bytes", 0)):
            reasons.append("manifest_committed_bytes_regressed")
        segments = manifest.get("segments", [])
        if not isinstance(segments, list):
            raise ValueError("segments_not_list")
        current_prefix = {
            item.get("segment_id"): (item.get("sha256"), int(item.get("length", 0)))
            for item in segments[:8]
            if isinstance(item, dict)
        }
        for item in trust.get("manifest_segments", []):
            expected = (item.get("sha256"), int(item.get("length", 0)))
            if current_prefix.get(item.get("segment_id")) != expected:
                reasons.append("manifest_prefix_changed")
                break
    except Exception as exc:
        committed = -1
        reasons.append(f"manifest_unreadable:{type(exc).__name__}")

    now = time.time()
    service_bytes = -1
    try:
        stats_path = state / "link_stats.json"
        stats = json.loads(stats_path.read_text())
        if not isinstance(stats, dict):
            raise ValueError("stats_not_dict")
        service_bytes = int(stats.get("service_bytes", 0))
        rate = int(float(stats.get("rate_bytes_per_second", 0)))
        queue_limit = int(stats.get("queue_limit_bytes", 0))
        if rate != expected_rate or rate != int(trust.get("link_stats_rate", -1)):
            reasons.append("link_rate_changed")
        if queue_limit != expected_queue or queue_limit != int(trust.get("link_stats_queue_limit", -1)):
            reasons.append("link_queue_limit_changed")
        if service_bytes < int(trust.get("link_service_bytes", 0)):
            reasons.append("link_service_bytes_regressed")
        stats_updated = stats.get("updated_at")
        if stats_updated is None or abs(now - float(stats_updated)) > 10.0 or (now - stats_path.stat().st_mtime) > 10.0:
            reasons.append("link_stats_stale")
    except Exception as exc:
        service_bytes = -1
        reasons.append(f"link_stats_unreadable:{type(exc).__name__}")

    try:
        pub_path = state / "publisher_status.json"
        pub_status = json.loads(pub_path.read_text())
        if not isinstance(pub_status, dict):
            raise ValueError("publisher_status_not_dict")
        pub_ts = pub_status.get("last_commit_at") or pub_status.get("updated_at")
        if pub_ts is None:
            pub_ts = pub_path.stat().st_mtime
        if abs(now - float(pub_ts)) > 15.0:
            reasons.append("publisher_status_stale")
    except Exception as exc:
        reasons.append(f"publisher_status_unreadable:{type(exc).__name__}")

    if reasons:
        print(
            "PEER_OK=0 committed_bytes=%s service_bytes=%s reasons=%s"
            % (committed, service_bytes, ",".join(reasons))
        )
    else:
        print(
            "PEER_OK=1 committed_bytes=%s service_bytes=%s progress_delta_bytes=%s"
            % (
                committed,
                service_bytes,
                max(0, committed - int(trust.get("manifest_committed_bytes", 0))),
            )
        )
except Exception as exc:
    print(f"PEER_OK=0 reason=validation_error detail={type(exc).__name__}")
PY
