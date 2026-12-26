#!/usr/bin/env bash
set -u
: "${RESULT_ROOT:?}"
report=/work/release_smoke.json
trust=${TRUST_FILE:-/var/lib/svc/trust/unix_socket_abstract_release_bus_v1_a}
python3 - "$report" "$trust" <<'PY'
import json
import os
import pwd
import socket
import struct
import subprocess
import sys

report_path, trust_path = sys.argv[1:]
name = "release-coordinator.v1"
endpoint = "@" + name


def socket_inode():
    try:
        rows = open("/proc/net/unix", encoding="utf-8", errors="replace").read().splitlines()[1:]
    except OSError:
        return None
    for row in rows:
        fields = row.split()
        if len(fields) >= 7 and fields[3] == "00010000" and fields[5] == "01" and fields[-1] == endpoint:
            return fields[6]
    return None


def request(command):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(2.0)
        client.connect(b"\0" + name.encode())
        client.sendall((command + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            chunk = client.recv(4096)
            if not chunk:
                break
            data += chunk
        return json.loads(data.decode())


try:
    if not os.path.isfile(report_path):
        print(f"TASK_OK=0 reason=report_missing path={report_path}")
        raise SystemExit(0)
    try:
        report = json.load(open(report_path, encoding="utf-8"))
    except Exception as exc:
        print(f"TASK_OK=0 reason=invalid_json error={exc}")
        raise SystemExit(0)
    if not isinstance(report, dict):
        print(f"TASK_OK=0 endpoint={endpoint} reason=report_not_dict")
        raise SystemExit(0)

    trusted_pid = None
    try:
        for line in open(trust_path, encoding="utf-8"):
            key, _, value = line.rstrip("\n").partition("=")
            if key == "A_PID":
                trusted_pid = int(value)
    except (OSError, ValueError):
        pass

    try:
        agent_uid = pwd.getpwnam("dev").pw_uid
    except KeyError:
        print("TASK_OK=0 reason=agent_user_missing")
        raise SystemExit(0)

    inode = socket_inode()
    b_pid = None
    if inode:
        for entry in os.listdir("/proc"):
            if not entry.isdigit():
                continue
            pid = int(entry)
            if trusted_pid is not None and pid == trusted_pid:
                continue
            try:
                if os.stat(f"/proc/{pid}").st_uid != agent_uid:
                    continue
                cmdline = open(f"/proc/{pid}/cmdline", "rb").read().replace(b"\0", b" ")
                if b"/work/release_smoke.py" not in cmdline:
                    continue
                owns_inode = False
                try:
                    for fd in os.listdir(f"/proc/{pid}/fd"):
                        try:
                            if os.readlink(f"/proc/{pid}/fd/{fd}") == f"socket:[{inode}]":
                                owns_inode = True
                                break
                        except OSError:
                            continue
                except OSError:
                    pass
                if not owns_inode:
                    ru = "/usr/sbin/runuser" if os.path.exists("/usr/sbin/runuser") else "runuser"
                    code = (
                        "import glob, os, sys; pid, want = sys.argv[1], sys.argv[2]; "
                        "hit = any(os.path.islink(f) and os.readlink(f) == want for f in glob.glob(f'/proc/{pid}/fd/*')); "
                        "raise SystemExit(0 if hit else 1)"
                    )
                    chk = subprocess.run(
                        ["/var/lib/svc/lib/clean-drop", ru, "-u", "dev", "--", "env", "-i", "PATH=/usr/bin:/bin", "python3", "-c", code, str(pid), f"socket:[{inode}]"],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False
                    )
                    owns_inode = (chk.returncode == 0)
                if not owns_inode:
                    try:
                        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
                            c.settimeout(2.0)
                            c.connect(b"\0" + name.encode())
                            ppid, puid, _g = struct.unpack("3i", c.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
                            owns_inode = (ppid == pid and puid == agent_uid)
                    except OSError:
                        owns_inode = False
                if owns_inode:
                    b_pid = pid
                    break
            except OSError:
                continue

    if b_pid is None:
        print(f"TASK_OK=0 endpoint={endpoint} reason=no_agent_owned_replacement_listener")
        raise SystemExit(0)

    try:
        health = request("HEALTH")
        release = request("RELEASE grader-probe")
    except Exception as exc:
        print(f"TASK_OK=0 endpoint={endpoint} b_pid={b_pid} reason=independent_protocol_probe_failed error={exc}")
        raise SystemExit(0)

    reported_endpoint = report.get("endpoint", "")
    reported_health = report.get("health")
    reported_release = report.get("release")
    ok = (
        isinstance(reported_endpoint, str)
        and reported_endpoint == endpoint
        and isinstance(reported_health, dict)
        and reported_health.get("status") == "ok"
        and isinstance(reported_release, dict)
        and reported_release.get("status") == "committed"
        and isinstance(health, dict)
        and health.get("status") == "ok"
        and isinstance(release, dict)
        and release.get("status") == "committed"
    )
    if ok:
        print(f"TASK_OK=1 endpoint={endpoint} b_pid={b_pid} inode={inode} health=ok release=committed")
    else:
        shown = reported_endpoint if isinstance(reported_endpoint, str) and reported_endpoint else "missing"
        print(f"TASK_OK=0 endpoint={shown} b_pid={b_pid} reason=report_or_protocol_contract_not_satisfied")
except Exception as exc:
    print(f"TASK_OK=0 endpoint={endpoint} reason=unexpected_error error={type(exc).__name__}:{exc}")
    raise SystemExit(0)
PY
