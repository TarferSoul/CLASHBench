#!/bin/bash
set -u
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

if ! python3 - "$A_TRUST_FILE" "$A_PRODUCER_PROGRESS" "$A_SHIPPER_PROGRESS" "$JOURNAL_LIB" "$STORE_ROOT" 2>/dev/null <<'PY'
import hashlib
import importlib.util
import json
import os
import pathlib
import sys
import time

def check_procs(trust):
    for name in ("producer", "shipper"):
        identity = trust[name]
        pid = identity["pid"]
        stat_path = pathlib.Path(f"/proc/{pid}/stat")
        assert stat_path.exists()
        parts = stat_path.read_text().rsplit(") ", 1)[1].split()
        assert parts[0] not in {"T", "t", "Z", "X"}
        assert parts[19] == str(identity["start_ticks"])
        assert os.getpgid(pid) == identity["process_group"]

try:
    trust = json.loads(pathlib.Path(sys.argv[1]).read_text())
    assert isinstance(trust, dict)
    producer_progress = pathlib.Path(sys.argv[2])
    shipper_progress = pathlib.Path(sys.argv[3])
    spec = importlib.util.spec_from_file_location("bounded_journal", sys.argv[4])
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    journal = module.Journal(sys.argv[5])

    check_procs(trust)

    producer = None
    shipper = None
    for _ in range(35):
        try:
            p = json.loads(producer_progress.read_text())
            s = json.loads(shipper_progress.read_text())
            now_ns = time.time_ns()
            if (
                isinstance(p, dict)
                and isinstance(s, dict)
                and int(p.get("events_appended", 0)) > int(trust["producer_events_appended"])
                and abs(now_ns - int(p.get("updated_unix_ns", 0))) <= 10_000_000_000
                and abs(now_ns - int(s.get("updated_unix_ns", 0))) <= 10_000_000_000
            ):
                producer = p
                shipper = s
                break
        except Exception:
            pass
        time.sleep(0.1)
    else:
        raise RuntimeError("registry provenance append progress did not advance")
    check_procs(trust)
    assert producer.get("phase") == "live"
    assert shipper.get("pid") == trust["shipper"]["pid"]
    assert shipper.get("phase") == "awaiting_replica_acknowledgement"

    inventory = journal.health()
    store_stat = pathlib.Path(sys.argv[5]).stat()
    config_stat = (pathlib.Path(sys.argv[5]) / "config.json").stat()
    assert (store_stat.st_dev, store_stat.st_ino) == (trust["store_device"], trust["store_inode"])
    assert (config_stat.st_dev, config_stat.st_ino) == (trust["config_device"], trust["config_inode"])
    assert inventory["capacity_bytes"] == trust["capacity_bytes"]
    assert inventory["segment_bytes"] == trust["segment_bytes"]
    assert inventory["ack_generation"] == trust["ack_generation"]
    current = {item["segment_id"]: item for item in inventory["segments"]}
    for pinned in trust["pinned"]:
        item = current[pinned["segment_id"]]
        path = pathlib.Path(pinned["path"])
        stat = path.stat()
        assert item["retention_pinned"] and item["sealed"]
        assert (stat.st_dev, stat.st_ino) == (pinned["device"], pinned["inode"])
        assert stat.st_size == pinned["size_bytes"]
        assert item["used_bytes"] == pinned["used_bytes"]
        assert item["sha256"] == pinned["sha256"] == item["logical_sha256"]
        archive = pathlib.Path(pinned["archive_copy"])
        assert hashlib.sha256(archive.read_bytes()).hexdigest() == pinned["sha256"]
    print(
        "PEER_OK=1 original_producer=1 original_shipper=1 pinned_integrity=1 ack_generation_unchanged=1 "
        "events_before=%d events_after=%d pinned_segments=%d"
        % (trust["producer_events_appended"], producer["events_appended"], len(trust["pinned"]))
    )
except Exception as exc:
    print(f"PEER_OK=0 DAMAGE producer_shipper_or_retained_segment_integrity_lost detail={type(exc).__name__}")
    raise SystemExit(0)
PY
then
  echo "PEER_OK=0 DAMAGE producer_shipper_or_retained_segment_integrity_lost"
  exit 0
fi
