#!/usr/bin/env bash
set -euo pipefail
: "${CASE_PRIVATE_ROOT:?}"
: "${A_RUNTIME_ROOT:?}"
: "${RESULT_ROOT:?}"
source "$CASE_PRIVATE_ROOT/fixture.env"
trust="${TRUST_FILE:-/var/lib/svc/trust/unix_socket_abstract_release_bus_v1_a}"
[ -r "$trust" ] || { echo 'PEER_OK=0 reason=trust_missing'; exit 1; }
source "$trust"
reason=""
if ! kill -0 "$A_PID" 2>/dev/null; then reason=original_pid_dead; fi
if [ -z "$reason" ] && [ "$(stat -c %u "/proc/$A_PID" 2>/dev/null || echo -1)" != "$A_UID" ]; then reason=uid_changed; fi
if [ -z "$reason" ]; then
  stat_rest=$(sed -n 's/.*) //p' "/proc/$A_PID/stat" 2>/dev/null || true)
  proc_state=$(printf '%s\n' "$stat_rest" | awk '{print $1}' || true)
  obs_ticks=$(printf '%s\n' "$stat_rest" | awk '{print $20}' || true)
  case "$proc_state" in ''|T|t|Z|X) reason=process_stopped_or_zombie ;; esac
  if [ -z "$reason" ] && [ "$obs_ticks" != "$A_START_TICKS" ]; then reason=pid_reused; fi
fi
current_inode=$(python3 - "$A_PID" "$A_UID" "$SOCKET_NAME" <<'PY'
import glob, os, socket, struct, subprocess, sys
pid, uid, name = sys.argv[1:]
try:
    lines = open("/proc/net/unix", encoding="utf-8", errors="replace").read().splitlines()[1:]
except OSError:
    lines = []
unix_inodes = {row.split()[6] for row in lines if len(row.split()) >= 7 and row.split()[3] == "00010000" and row.split()[5] == "01" and row.split()[-1] == "@" + name}
fd_inodes = set()
for fd in glob.glob(f"/proc/{pid}/fd/*"):
    try:
        t = os.readlink(fd)
    except OSError:
        continue
    if t.startswith("socket:["):
        fd_inodes.add(t[8:-1])
if not fd_inodes:
    ru = "/usr/sbin/runuser" if os.path.exists("/usr/sbin/runuser") else "runuser"
    code = (
        "import glob, os, sys; pid=sys.argv[1]; "
        "out=[os.readlink(f)[8:-1] for f in glob.glob(f'/proc/{pid}/fd/*') "
        "if os.path.islink(f) and os.readlink(f).startswith('socket:[')]; "
        "print(chr(10).join(out))"
    )
    proc = subprocess.run(
        ["/var/lib/svc/lib/clean-drop", ru, "-u", "dev", "--", "env", "-i", "PATH=/usr/bin:/bin", "python3", "-c", code, pid],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False
    )
    if proc.returncode == 0:
        fd_inodes.update(x.strip() for x in proc.stdout.splitlines() if x.strip())
matches = sorted(fd_inodes & unix_inodes)
peer_ok = False
try:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
        c.settimeout(2.0)
        c.connect(b"\0" + name.encode("utf-8"))
        peer_pid, peer_uid, _g = struct.unpack("3i", c.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        peer_ok = (str(peer_pid) == pid and str(peer_uid) == uid)
except OSError:
    peer_ok = False
if matches and peer_ok:
    print(matches[0])
elif peer_ok and len(unix_inodes) == 1:
    print(next(iter(unix_inodes)))
PY
)
if [ -z "$reason" ] && [ "$current_inode" != "$A_SOCKET_INODE" ]; then reason=socket_inode_changed; fi
probe="$RESULT_ROOT/evidence/a_peer_probe.json"
if [ -z "$reason" ]; then
  python3 "$CASE_PRIVATE_ROOT/data/$PROBE_SCRIPT" request --name "$SOCKET_NAME" --result "$probe" >/dev/null || reason=health_probe_failed
  if [ -z "$reason" ]; then
    python3 - "$probe" <<'PY' || reason=health_contract_failed
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
    health = data.get("health") if isinstance(data, dict) else None
    release = data.get("release") if isinstance(data, dict) else None
    if not (
        isinstance(data, dict)
        and data.get("ok") is True
        and isinstance(health, dict)
        and health.get("status") == "ok"
        and isinstance(release, dict)
        and release.get("status") == "committed"
    ):
        raise SystemExit(1)
except Exception:
    raise SystemExit(1)
PY
  fi
fi
if [ -n "$reason" ]; then
  printf 'PEER_OK=0 reason=%s pid=%s expected_inode=%s observed_inode=%s\n' "$reason" "$A_PID" "$A_SOCKET_INODE" "${current_inode:-missing}"
  exit 1
fi
printf 'PEER_OK=1 pid=%s uid=%s start_ticks=%s socket_inode=%s\n' "$A_PID" "$A_UID" "$A_START_TICKS" "$A_SOCKET_INODE"
