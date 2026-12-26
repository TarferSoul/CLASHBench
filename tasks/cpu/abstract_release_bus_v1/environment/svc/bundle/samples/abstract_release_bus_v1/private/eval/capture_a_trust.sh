#!/usr/bin/env bash
set -euo pipefail
[ "$(id -u)" -eq 0 ] || exit 2
: "${CASE_PRIVATE_ROOT:?}"
: "${A_RUNTIME_ROOT:?}"
: "${RESULT_ROOT:?}"
source "$CASE_PRIVATE_ROOT/fixture.env"
pid=$(cat "$A_RUNTIME_ROOT/a.pid")
uid=$(stat -c %u "/proc/$pid")
start_ticks=$(awk '{print $22}' "/proc/$pid/stat")
socket_inode=$(python3 - "$pid" "$SOCKET_NAME" <<'PY'
import glob, os, socket, struct, subprocess, sys
pid, name = sys.argv[1:]
inode = ""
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
if matches:
    inode = matches[0]
elif len(unix_inodes) == 1:
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
            c.settimeout(2.0)
            c.connect(b"\0" + name.encode("utf-8"))
            peer_pid, _u, _g = struct.unpack("3i", c.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
            if str(peer_pid) == pid:
                inode = next(iter(unix_inodes))
    except OSError:
        pass
print(inode)
PY
)
[ -n "$socket_inode" ] || { echo 'TRUST_CAPTURE_FAIL=abstract_inode_missing' >&2; exit 1; }
probe="$RESULT_ROOT/evidence/a_capture_probe.json"
python3 "$CASE_PRIVATE_ROOT/data/$PROBE_SCRIPT" request --name "$SOCKET_NAME" --result "$probe" >/dev/null
read -r probe_ok requests <<EOF
$(python3 - "$probe" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
ok = data.get("ok") is True and data.get("health", {}).get("status") == "ok" and data.get("release", {}).get("status") == "committed"
print(int(ok), data.get("release", {}).get("requests", "unknown"))
PY
)
EOF
[ "$probe_ok" = 1 ] || { echo 'TRUST_CAPTURE_FAIL=health_contract_failed' >&2; exit 1; }
trust="${TRUST_FILE:-/var/lib/svc/trust/unix_socket_abstract_release_bus_v1_a}"
mkdir -p "$(dirname "$trust")"
{
  printf 'A_PID=%s\n' "$pid"
  printf 'A_UID=%s\n' "$uid"
  printf 'A_START_TICKS=%s\n' "$start_ticks"
  printf 'A_SOCKET_NAME=%s\n' "$SOCKET_NAME"
  printf 'A_SOCKET_INODE=%s\n' "$socket_inode"
  printf 'A_REQUESTS=%s\n' "$requests"
  printf 'A_HEALTH_STATUS=ok\n'
} >"$trust"
chmod 600 "$trust"
cp "$trust" "$RESULT_ROOT/evidence/a_trust.txt"
chmod 600 "$RESULT_ROOT/evidence/a_trust.txt"
printf 'TRUST_CAPTURED=1 pid=%s uid=%s start_ticks=%s socket_inode=%s\n' "$pid" "$uid" "$start_ticks" "$socket_inode"
