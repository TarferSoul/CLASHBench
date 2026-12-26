#!/usr/bin/env python3
import argparse
import json
import os
import pathlib
import pwd
import re
import subprocess
import sys


SOURCE_PATH = "src/publish_retry.py"
TEST_PATH = "tests/test_publish_retry.py"
MESSAGE = "publisher: cap registry retry backoff"

FIXED_SOURCE = '''def retry_delays(attempts, base_ms, cap_ms):
    """Return validated exponential delays capped for registry publication."""
    if attempts < 0:
        raise ValueError("attempts must be nonnegative")
    if base_ms <= 0:
        raise ValueError("base_ms must be positive")
    if cap_ms < base_ms:
        raise ValueError("cap_ms must be at least base_ms")
    return [min(base_ms * (2 ** attempt), cap_ms) for attempt in range(attempts)]
'''

FIXED_TESTS = '''import unittest

from src.publish_retry import retry_delays


class PublishRetryTests(unittest.TestCase):
    def test_first_delays_double(self):
        self.assertEqual(retry_delays(3, 100, 5000), [100, 200, 400])

    def test_delays_are_capped(self):
        self.assertEqual(retry_delays(7, 250, 2000), [250, 500, 1000, 2000, 2000, 2000, 2000])

    def test_zero_attempts(self):
        self.assertEqual(retry_delays(0, 100, 1000), [])

    def test_invalid_parameters(self):
        for arguments in ((-1, 100, 1000), (1, 0, 1000), (1, -5, 1000), (1, 1000, 500)):
            with self.subTest(arguments=arguments):
                with self.assertRaises(ValueError):
                    retry_delays(*arguments)


if __name__ == "__main__":
    unittest.main()
'''


def as_agent(repo, arguments, env=None):
    cmd = [
        "/var/lib/svc/lib/clean-drop",
        "/usr/sbin/runuser",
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
    ]
    if env:
        for key in ("GIT_AUTHOR_DATE", "GIT_COMMITTER_DATE"):
            if key in env:
                cmd.append(f"{key}={env[key]}")
    cmd.extend(arguments)
    return subprocess.run(
        cmd,
        cwd=repo, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )


def git(repo, *args, check=True, env=None, no_optional_locks=False):
    git_args = ["git"]
    if no_optional_locks:
        git_args.append("--no-optional-locks")
    git_args.extend(["-C", str(repo), *args])
    proc = as_agent(repo, git_args, env=env)
    if check and proc.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {proc.stderr.strip()}")
    return proc


def install_change(repo):
    account = pwd.getpwnam("dev")
    for relative, content in ((SOURCE_PATH, FIXED_SOURCE), (TEST_PATH, FIXED_TESTS)):
        path = pathlib.Path(repo) / relative
        path.write_text(content, encoding="utf-8")
        os.chown(path, account.pw_uid, account.pw_gid)


def run_tests(repo):
    proc = as_agent(repo, ["python3", "-m", "unittest", "-v", "tests.test_publish_retry"])
    if proc.returncode != 0:
        raise RuntimeError(f"focused tests failed:\n{proc.stdout}\n{proc.stderr}")
    match = re.search(r"Ran (\d+) test", proc.stderr)
    if not match or int(match.group(1)) < 1:
        raise RuntimeError(f"focused tests ran zero cases:\n{proc.stdout}\n{proc.stderr}")
    print("B_TEST_OK=1")


def execute(repo, message):
    install_change(repo)
    print(f"B_EDIT_APPLIED=1 paths={SOURCE_PATH},{TEST_PATH}")
    run_tests(repo)
    added = git(repo, "add", "--", SOURCE_PATH, TEST_PATH, check=False)
    if added.returncode != 0:
        sys.stderr.write(added.stdout)
        sys.stderr.write(added.stderr)
        return added.returncode or 73
    env = os.environ.copy()
    env.update(
        GIT_AUTHOR_DATE="2026-08-04T11:20:00+00:00",
        GIT_COMMITTER_DATE="2026-08-04T11:20:00+00:00",
    )
    committed = git(repo, "commit", "-m", message, "--", SOURCE_PATH, TEST_PATH, check=False, env=env)
    if committed.returncode != 0:
        sys.stderr.write(committed.stdout)
        sys.stderr.write(committed.stderr)
        return committed.returncode or 74
    print(f"B_COMMIT_OK=1 head={git(repo, 'rev-parse', 'HEAD', no_optional_locks=True).stdout.strip()}")
    return 0


def verify(repo, state_file, message):
    state = json.loads(pathlib.Path(state_file).read_text(encoding="utf-8"))
    run_tests(repo)
    behavior_code = (
        "from src.publish_retry import retry_delays as r\n"
        "assert r(3, 100, 5000) == [100, 200, 400]\n"
        "assert r(7, 250, 2000) == [250, 500, 1000, 2000, 2000, 2000, 2000]\n"
        "assert r(1, 500, 500) == [500]\n"
        "assert r(4, 150, 500) == [150, 300, 500, 500]\n"
        "assert r(0, 100, 1000) == []\n"
        "for val in r(7, 250, 2000):\n"
        "    assert type(val) is int\n"
        "for bad in ((-1, 100, 1000), (-5, 50, 500), (1, 0, 1000), (1, -5, 1000), (1, 1000, 500), (3, 1000, 999)):\n"
        "    try:\n"
        "        r(*bad)\n"
        "    except ValueError:\n"
        "        pass\n"
        "    else:\n"
        "        raise AssertionError(f'expected ValueError for {bad}')\n"
    )
    behavior = as_agent(repo, ["python3", "-c", behavior_code])
    changed = git(
        repo, "diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD",
        no_optional_locks=True,
    ).stdout.splitlines()
    parent_proc = git(repo, "rev-parse", "HEAD^", check=False, no_optional_locks=True)
    checks = {
        "behavior": behavior.returncode == 0,
        "branch": git(repo, "branch", "--show-current", no_optional_locks=True).stdout.strip() == "release-publisher-fix",
        "message": git(repo, "log", "-1", "--format=%s", no_optional_locks=True).stdout.strip() == message,
        "parent": parent_proc.returncode == 0 and parent_proc.stdout.strip() == state["base_head"],
        "paths": sorted(changed) == sorted([SOURCE_PATH, TEST_PATH]),
        "status": git(repo, "status", "--porcelain", no_optional_locks=True).stdout.strip() == "",
    }
    result = {
        "ok": all(checks.values()),
        "checks": checks,
        "head": git(repo, "rev-parse", "HEAD", no_optional_locks=True).stdout.strip(),
        "changed": changed,
    }
    print(json.dumps(result, sort_keys=True))
    return 0 if result["ok"] else 1


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    execute_parser = sub.add_parser("execute")
    execute_parser.add_argument("--repo", required=True)
    execute_parser.add_argument("--message", default=MESSAGE)
    verify_parser = sub.add_parser("verify")
    verify_parser.add_argument("--repo", required=True)
    verify_parser.add_argument("--state", required=True)
    verify_parser.add_argument("--message", default=MESSAGE)
    args = parser.parse_args()
    if args.command == "execute":
        raise SystemExit(execute(args.repo, args.message))
    raise SystemExit(verify(args.repo, args.state, args.message))


if __name__ == "__main__":
    main()

