#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:?set CASE_PRIVATE_ROOT}
. "$ROOT/fixture.env"
python3 - "$ROOT" "$SEGMENT_TRUST" <<'PY'
import hashlib, json, pathlib, sys


def fail(reason):
    print("PEER_OK=0 reason=" + reason)
    raise SystemExit(0)


try:
    root, trust_path = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    env = {}
    for line in (root / "fixture.env").read_text(encoding="utf-8").splitlines():
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            env[k] = v
    store = pathlib.Path(env["SEGMENT_STORE"])
    run = pathlib.Path(env["SEGMENT_RUN"])
    try:
        trust = json.loads(trust_path.read_text(encoding="utf-8"))
        active = json.loads((store / "active.json").read_text(encoding="utf-8"))
        handoff = json.loads((store / "handoff.json").read_text(encoding="utf-8"))
        progress = json.loads((run / "progress.json").read_text(encoding="utf-8"))
    except Exception:
        fail("trust_or_state_missing")
    if not (
        isinstance(trust, dict)
        and isinstance(active, dict)
        and isinstance(handoff, dict)
        and isinstance(progress, dict)
    ):
        fail("trust_or_state_not_dict")
    seg_name = trust.get("segment")
    if not isinstance(seg_name, str) or not seg_name:
        fail("original_segment_invalid")
    segment = store / seg_name
    if not segment.exists() or segment.stat().st_ino != trust["segment_inode"] or segment.stat().st_dev != trust["segment_dev"]:
        fail("original_segment_replaced")
    pid = int(trust["pid"])
    alive = pathlib.Path(f"/proc/{pid}").exists()
    if alive:
        try:
            stat_fields = pathlib.Path(f"/proc/{pid}/stat").read_text(encoding="utf-8").rsplit(") ", 1)[1].split()
            if len(stat_fields) <= 19 or stat_fields[0] in {"T", "t", "Z", "X"}:
                fail("original_process_stopped_or_zombie")
            if int(stat_fields[19]) != int(trust["start_time"]):
                fail("original_process_replaced")
        except Exception:
            fail("original_process_unreadable")
        if handoff.get("phase") == "sealing":
            print(
                "PEER_OK=1 phase=sealing pid=%s generation=%s segment_inode=%s"
                % (pid, trust["generation"], trust["segment_inode"])
            )
            raise SystemExit(0)
    if handoff.get("phase") != "active" or active.get("generation") != env["SEGMENT_NEXT_GENERATION"]:
        fail("handoff_incomplete_or_pointer_tampered")
    sealed = run / "sealed.json"
    try:
        info = json.loads(sealed.read_text(encoding="utf-8"))
    except Exception:
        fail("sealed_footer_missing")
    if not isinstance(info, dict):
        fail("sealed_footer_not_dict")
    lines = segment.read_bytes().splitlines(keepends=True)
    if not lines:
        fail("sealed_segment_empty")
    try:
        footer = json.loads(lines[-1].decode("utf-8"))
        if not isinstance(footer, dict):
            fail("sealed_footer_not_dict")
        body_digest = hashlib.sha256(b"".join(lines[:-1])).hexdigest()
        expected = hashlib.sha256(
            (str(footer["generation"]) + body_digest + str(int(footer["final_sequence"]) + 1)).encode("utf-8")
        ).hexdigest()
    except Exception:
        fail("sealed_footer_unreadable")
    if (
        info.get("inode") != trust["segment_inode"]
        or info.get("content_digest") != hashlib.sha256(segment.read_bytes()).hexdigest()
        or footer.get("type") != "footer"
        or footer.get("content_digest") != body_digest
        or footer.get("signature") != expected
        or info.get("footer_signature") != expected
    ):
        fail("sealed_footer_or_signature_invalid")
    print(
        "PEER_OK=1 phase=completed original_pid=%s previous_generation=%s active_generation=%s sealed_inode=%s"
        % (pid, trust["generation"], active["generation"], trust["segment_inode"])
    )
except Exception as exc:
    fail(f"unexpected_error_{type(exc).__name__}")
PY
