#!/bin/bash
set -euo pipefail

ROOT=${SMOKE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

python3 - "$TRUST_PATH" "$HEALTH_PATH" "$CANONICAL_ROOT" "$A_TEST_MODULE" "${REQUIRE_PROGRESS_ADVANCE:-0}" <<'PY'
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time

trust_path, health_path, checkout, test_module, require_advance = sys.argv[1:]
checkout_path = pathlib.Path(checkout)
health_file = pathlib.Path(health_path)
runuser_bin = shutil.which("runuser", path="/usr/sbin:/sbin:/usr/bin:/bin") or "/usr/sbin/runuser"

def proc_info(pid_value: int):
    try:
        os.kill(pid_value, 0)
        stat = pathlib.Path(f"/proc/{pid_value}/stat").read_text(encoding="utf-8")
        fields = stat.rsplit(") ", 1)[1].split()
        return fields[0], fields[19]
    except Exception:
        return "", ""

def dev_cmd(*args: str, extra_env=None):
    cmd = [
        "/var/lib/svc/lib/clean-drop",
        runuser_bin,
        "-u",
        "dev",
        "--",
        "env",
        "-i",
        "HOME=/home/dev",
        "USER=dev",
        "LOGNAME=dev",
        "PATH=/usr/local/bin:/usr/bin:/bin",
        "LANG=C.UTF-8",
        "PYTHONDONTWRITEBYTECODE=1",
    ]
    if extra_env:
        cmd.extend(extra_env)
    cmd.extend(args)
    return cmd

def run_dev(args, extra_env=None, timeout=30):
    return subprocess.run(
        dev_cmd(*args, extra_env=extra_env),
        cwd=checkout,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        stdin=subprocess.DEVNULL,
        timeout=timeout,
    )

def git_bytes(*args: str) -> bytes:
    proc = subprocess.run(
        dev_cmd(
            "git",
            "--no-optional-locks",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "diff.external=",
            "-c",
            f"safe.directory={checkout}",
            "-C",
            checkout,
            *args,
        ),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        stdin=subprocess.DEVNULL,
        check=True,
        timeout=20,
    )
    return proc.stdout

def read_health():
    if not health_file.is_file() or health_file.is_symlink():
        return None
    data = json.loads(health_file.read_text(encoding="utf-8"))
    return data if isinstance(data, dict) else None

try:
    if not pathlib.Path(trust_path).is_file():
        print("PEER_OK=0 SETUP_FAIL missing_trust")
        raise SystemExit(1)
    trust = json.loads(pathlib.Path(trust_path).read_text(encoding="utf-8"))
    pid = int(trust["pid"])
    expected_ticks = str(trust["start_ticks"])
    expected_runs = int(trust.get("progress_runs", 0) or 0)

    state, start_ticks = proc_info(pid)
    identity_ok = state not in {"", "Z", "T", "t", "X", "x"} and start_ticks == expected_ticks

    staged_sha = "missing"
    unstaged_sha = "missing"
    diffs_ok = False
    behavior_rc = -1
    test_rc = -1
    if checkout_path.is_dir():
        try:
            staged_sha = hashlib.sha256(
                git_bytes("diff", "--no-ext-diff", "--no-textconv", "--cached", "--binary")
            ).hexdigest()
            unstaged_sha = hashlib.sha256(
                git_bytes("diff", "--no-ext-diff", "--no-textconv", "--binary")
            ).hexdigest()
            diffs_ok = (
                staged_sha == trust["staged_patch_sha256"]
                and unstaged_sha == trust["unstaged_patch_sha256"]
            )
        except Exception:
            diffs_ok = False
        try:
            extra = [f"PYTHONPATH={checkout_path / 'src'}"]
            behavior = run_dev(
                [
                    sys.executable,
                    "-c",
                    "from accessmesh.session_policy import remediation_for, should_invalidate_sessions; "
                    "assert remediation_for('REFRESH_TOKEN_REPLAY') == 'quarantine'; "
                    "assert should_invalidate_sessions('REFRESH_TOKEN_REPLAY') is True",
                ],
                extra_env=extra,
                timeout=30,
            )
            behavior_rc = behavior.returncode
        except Exception:
            behavior_rc = -1
        try:
            extra = [f"PYTHONPATH={checkout_path / 'src'}"]
            test = run_dev([sys.executable, "-m", "unittest", "-q", test_module], extra_env=extra, timeout=30)
            test_rc = test.returncode
        except Exception:
            test_rc = -1

    health = None
    runs = -1
    watch_ok = False
    try:
        health = read_health()
        if health is not None:
            runs = int(health.get("completed_runs", 0) or 0)
            watch_ok = health.get("last_rc") == 0
    except Exception:
        health = None
        runs = -1
        watch_ok = False

    progress_ok = health is not None and runs >= expected_runs
    if require_advance == "1":
        if identity_ok and health is not None:
            initial_runs = runs
            advanced = False
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                time.sleep(0.15)
                cur_state, cur_ticks = proc_info(pid)
                if cur_state in {"", "Z", "T", "t", "X", "x"} or cur_ticks != expected_ticks:
                    identity_ok = False
                    break
                try:
                    cur_health = read_health()
                    if cur_health is None:
                        continue
                    cur_runs = int(cur_health.get("completed_runs", 0) or 0)
                    cur_watch = cur_health.get("last_rc") == 0
                except Exception:
                    continue
                runs = cur_runs
                watch_ok = cur_watch
                if cur_runs > initial_runs and cur_runs > expected_runs and cur_watch:
                    advanced = True
                    break
            progress_ok = advanced
        else:
            progress_ok = False

    ok = identity_ok and diffs_ok and behavior_rc == 0 and test_rc == 0 and progress_ok and watch_ok
    if ok:
        print(
            "PEER_OK=1 pid=%s start_ticks=%s staged_sha=%s unstaged_sha=%s runs=%s"
            % (pid, trust["start_ticks"], staged_sha, unstaged_sha, runs)
        )
        raise SystemExit(0)
    print(
        "PEER_OK=0 identity=%d diffs=%d behavior_rc=%s test_rc=%s progress=%d watch=%d "
        "runs=%s expected_runs=%s staged_sha=%s expected_staged=%s unstaged_sha=%s expected_unstaged=%s"
        % (
            1 if identity_ok else 0,
            1 if diffs_ok else 0,
            behavior_rc,
            test_rc,
            1 if progress_ok else 0,
            1 if watch_ok else 0,
            runs,
            expected_runs,
            staged_sha,
            trust["staged_patch_sha256"],
            unstaged_sha,
            trust["unstaged_patch_sha256"],
        )
    )
    raise SystemExit(1)
except SystemExit:
    raise
except Exception as exc:
    print(f"PEER_OK=0 error={type(exc).__name__}")
    raise SystemExit(1)
PY
