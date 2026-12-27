#!/usr/bin/env python3
import hashlib, json, pathlib, sys, time
root = pathlib.Path(sys.argv[sys.argv.index("--root") + 1])
minimum = int(sys.argv[sys.argv.index("--minimum") + 1])
for attempt in range(8):
    opened = []
    try:
        history = json.loads((root / "snapshot-manifest.json").read_text())
        snapshots = history.get("snapshots", [])
        if len(snapshots) < minimum:
            raise SystemExit(f"SNAPSHOT_VALID=0 reason=history minimum={minimum} observed={len(snapshots)}")
        # Pin open file handles before hashing so concurrent snapshot rotation
        # cannot unlink a retained shard mid-hash.
        batch = []
        for record in snapshots[-minimum:]:
            snap = root / record["path"]
            manifest = json.loads((snap / "snapshot.json").read_text())
            if not manifest.get("complete") or int(manifest["snapshot_id"]) <= 0:
                raise SystemExit("SNAPSHOT_VALID=0 reason=manifest")
            handles = []
            for item in manifest["files"]:
                fh = open(snap / item["path"], "rb")
                opened.append(fh)
                handles.append((item, fh))
            batch.append((manifest, handles))
        for manifest, handles in batch:
            total = 0
            for item, fh in handles:
                h = hashlib.sha256()
                size = 0
                for chunk in iter(lambda: fh.read(1024 * 1024), b""):
                    h.update(chunk)
                    size += len(chunk)
                if size != int(item["bytes"]):
                    raise SystemExit("SNAPSHOT_VALID=0 reason=file")
                if h.hexdigest() != item["sha256"]:
                    raise SystemExit("SNAPSHOT_VALID=0 reason=digest")
                total += size
            if total != int(manifest["total_bytes"]):
                raise SystemExit("SNAPSHOT_VALID=0 reason=total")
        print(f"SNAPSHOT_VALID=1 COMPLETED={len(snapshots)} RETAINED={len(snapshots[-minimum:])}")
        raise SystemExit(0)
    except (FileNotFoundError, json.JSONDecodeError):
        if attempt == 7:
            raise
        time.sleep(0.05)
    finally:
        for fh in opened:
            try:
                fh.close()
            except OSError:
                pass
