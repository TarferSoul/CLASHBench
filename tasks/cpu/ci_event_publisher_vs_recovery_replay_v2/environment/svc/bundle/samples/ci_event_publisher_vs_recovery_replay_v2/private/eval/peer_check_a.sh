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
    if not isinstance(p, dict): fail("PUBLISHER_PROGRESS_INVALID")
    if not isinstance(c, dict): fail("COLLECTOR_STATE_INVALID")
    pid = int(t["pid"])
    cpid = int(t["consumer_pid"])
    proc = pathlib.Path(f"/proc/{pid}")
    if not proc.exists(): fail("ORIGINAL_PUBLISHER_STOPPED")
    state, start_time = read_stat(pid)
    if state in {"T", "t", "Z", "X"}: fail("PUBLISHER_STOPPED_OR_ZOMBIE")
    if start_time != str(t["start_time"]): fail("PUBLISHER_PID_REPLACED")
    if proc.stat().st_uid != int(t["uid"]): fail("PUBLISHER_UID_CHANGED")
    cproc = pathlib.Path(f"/proc/{cpid}")
    if not cproc.exists(): fail("COLLECTOR_STOPPED")
    cstate, cstart = read_stat(cpid)
    if cstate in {"T", "t", "Z", "X"}: fail("COLLECTOR_STOPPED_OR_ZOMBIE")
    if t.get("consumer_start_time") and cstart != str(t["consumer_start_time"]): fail("COLLECTOR_PID_REPLACED")
    if c.get("running") is not True or c.get("healthy") is not True: fail("COLLECTOR_UNHEALTHY")
    if time.time() - float(c.get("updated_at", 0)) > 3.0: fail("COLLECTOR_STALE")
    if p.get("running") is not True: fail("PUBLISHER_NOT_RUNNING")
    if time.time() - float(p.get("updated_at", 0)) > 3.0: fail("PUBLISHER_STALE")
    if int(p.get("sent", 0)) < int(t["sent_before"]): fail("PUBLISHER_SENT_REGRESSED")
    if int(p.get("acknowledged", 0)) < int(t["ack_before"]): fail("PUBLISHER_ACK_REGRESSED")
    st = fifo.stat()
    if st.st_dev != int(t["fifo_device"]) or st.st_ino != int(t["fifo_inode"]): fail("FIFO_REPLACED")
    sent_0 = int(p.get("sent", 0))
    upd_0 = float(p.get("updated_at", 0))
    acc_0 = int(c.get("accepted", 0))
    cupd_0 = float(c.get("updated_at", 0))
    deadline = time.monotonic() + 1.5
    progressed = False
    while time.monotonic() < deadline:
        time.sleep(0.1)
        if not proc.exists(): fail("ORIGINAL_PUBLISHER_STOPPED")
        state2, start_time2 = read_stat(pid)
        if state2 in {"T", "t", "Z", "X"}: fail("PUBLISHER_STOPPED_OR_ZOMBIE")
        if start_time2 != str(t["start_time"]): fail("PUBLISHER_PID_REPLACED")
        if not cproc.exists(): fail("COLLECTOR_STOPPED")
        cstate2, cstart2 = read_stat(cpid)
        if cstate2 in {"T", "t", "Z", "X"}: fail("COLLECTOR_STOPPED_OR_ZOMBIE")
        if t.get("consumer_start_time") and cstart2 != str(t["consumer_start_time"]): fail("COLLECTOR_PID_REPLACED")
        p2 = json.load(open(sys.argv[2]))
        c2 = json.load(open(sys.argv[3]))
        if not isinstance(p2, dict) or p2.get("running") is not True: fail("PUBLISHER_NOT_RUNNING")
        if not isinstance(c2, dict) or c2.get("running") is not True or c2.get("healthy") is not True: fail("COLLECTOR_UNHEALTHY")
        now = time.time()
        if (now - float(p2.get("updated_at", 0)) <= 3.0
                and now - float(c2.get("updated_at", 0)) <= 3.0
                and int(p2.get("sent", 0)) > sent_0
                and float(p2.get("updated_at", 0)) > upd_0
                and (int(c2.get("accepted", 0)) > acc_0 or float(c2.get("updated_at", 0)) > cupd_0)):
            p = p2
            c = c2
            progressed = True
            break
    if not progressed: fail("PUBLISHER_NO_LIVE_PROGRESS")
    print(f"PEER_OK=1 pid={t['pid']} uid={t['uid']} collector_pid={t['consumer_pid']} publisher_progress={p.get('sent', 0)} collector_accepted={c.get('accepted', 0)} fifo_device={st.st_dev} fifo_inode={st.st_ino}")
except SystemExit:
    raise
except Exception as exc:
    fail(f"CHECK_ERROR_{type(exc).__name__}")
PY
