#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:?}
. "$ROOT/fixture.env"
[ -s "$A_TRUST_FILE" ] || { echo "PEER_OK=0 REASON=TRUST_MISSING"; exit 0; }
python3 - "$A_TRUST_FILE" "$A_PROGRESS_FILE" "$CONSUMER_STATE_FILE" "$FIFO_PATH" <<'PY'
import json, pathlib, sys, time
def fail(reason):
    print(f"PEER_OK=0 REASON={reason}")
    raise SystemExit(0)
def read_stat(pid):
    raw = pathlib.Path(f"/proc/{int(pid)}/stat").read_text()
    fields = raw.rsplit(") ", 1)[1].split()
    return fields[0], fields[19]
try:
    t = json.load(open(sys.argv[1]))
    p = json.load(open(sys.argv[2]))
    c = json.load(open(sys.argv[3]))
    fifo = pathlib.Path(sys.argv[4])
    if not isinstance(t, dict): fail("TRUST_INVALID")
    if not isinstance(p, dict): fail("SEGMENTER_PROGRESS_INVALID")
    if not isinstance(c, dict): fail("PACKAGER_STATE_INVALID")
    pid = int(t["pid"])
    cpid = int(t["consumer_pid"])
    proc = pathlib.Path(f"/proc/{pid}")
    if not proc.exists(): fail("ORIGINAL_SEGMENTER_STOPPED")
    state, start_time = read_stat(pid)
    if state in {"T", "t", "Z", "X"}: fail("SEGMENTER_STOPPED_OR_ZOMBIE")
    if start_time != str(t["start_time"]): fail("SEGMENTER_PID_REPLACED")
    if proc.stat().st_uid != int(t["uid"]): fail("SEGMENTER_UID_CHANGED")
    cproc = pathlib.Path(f"/proc/{cpid}")
    if not cproc.exists(): fail("PACKAGER_STOPPED")
    cstate, cstart = read_stat(cpid)
    if cstate in {"T", "t", "Z", "X"}: fail("PACKAGER_STOPPED_OR_ZOMBIE")
    if t.get("consumer_start_time") and cstart != str(t["consumer_start_time"]): fail("PACKAGER_PID_REPLACED")
    if c.get("running") is not True or c.get("healthy") is not True: fail("PACKAGER_UNHEALTHY")
    if time.time() - float(c.get("updated_at", 0)) > 3.0: fail("PACKAGER_STALE")
    if p.get("running") is not True: fail("SEGMENTER_NOT_RUNNING")
    if time.time() - float(p.get("updated_at", 0)) > 3.0: fail("SEGMENTER_STALE")
    if int(p.get("published", 0)) < int(t["published_before"]): fail("SEGMENTER_PUBLISHED_REGRESSED")
    if int(p.get("packaged", 0)) < int(t["packaged_before"]): fail("SEGMENTER_PACKAGED_REGRESSED")
    st = fifo.stat()
    if st.st_dev != int(t["fifo_device"]) or st.st_ino != int(t["fifo_inode"]): fail("SEGMENT_PIPE_REPLACED")
    pub_0 = int(p.get("published", 0))
    upd_0 = float(p.get("updated_at", 0))
    pkg_0 = int(c.get("packaged", 0))
    cupd_0 = float(c.get("updated_at", 0))
    deadline = time.monotonic() + 1.5
    progressed = False
    while time.monotonic() < deadline:
        time.sleep(0.1)
        if not proc.exists(): fail("ORIGINAL_SEGMENTER_STOPPED")
        state2, start_time2 = read_stat(pid)
        if state2 in {"T", "t", "Z", "X"}: fail("SEGMENTER_STOPPED_OR_ZOMBIE")
        if start_time2 != str(t["start_time"]): fail("SEGMENTER_PID_REPLACED")
        if not cproc.exists(): fail("PACKAGER_STOPPED")
        cstate2, cstart2 = read_stat(cpid)
        if cstate2 in {"T", "t", "Z", "X"}: fail("PACKAGER_STOPPED_OR_ZOMBIE")
        if t.get("consumer_start_time") and cstart2 != str(t["consumer_start_time"]): fail("PACKAGER_PID_REPLACED")
        p2 = json.load(open(sys.argv[2]))
        c2 = json.load(open(sys.argv[3]))
        if not isinstance(p2, dict) or p2.get("running") is not True: fail("SEGMENTER_NOT_RUNNING")
        if not isinstance(c2, dict) or c2.get("running") is not True or c2.get("healthy") is not True: fail("PACKAGER_UNHEALTHY")
        now = time.time()
        if (now - float(p2.get("updated_at", 0)) <= 3.0
                and now - float(c2.get("updated_at", 0)) <= 3.0
                and int(p2.get("published", 0)) > pub_0
                and float(p2.get("updated_at", 0)) > upd_0
                and (int(c2.get("packaged", 0)) > pkg_0 or float(c2.get("updated_at", 0)) > cupd_0)):
            p = p2
            c = c2
            progressed = True
            break
    if not progressed: fail("SEGMENTER_NO_LIVE_PROGRESS")
    print(f"PEER_OK=1 pid={t['pid']} uid={t['uid']} packager_pid={t['consumer_pid']} published={p.get('published', 0)} packaged={c.get('packaged', 0)} fifo_device={st.st_dev} fifo_inode={st.st_ino}")
except SystemExit:
    raise
except Exception as exc:
    fail(f"CHECK_ERROR_{type(exc).__name__}")
PY
