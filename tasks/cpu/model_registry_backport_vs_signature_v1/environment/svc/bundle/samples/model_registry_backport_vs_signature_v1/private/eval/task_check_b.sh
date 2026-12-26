#!/usr/bin/env bash
set -euo pipefail

ROOT=${CASE_PRIVATE_ROOT:?set CASE_PRIVATE_ROOT}
. "$ROOT/fixture.env"

python3 - "$CANONICAL_REPO" "$FIXTURE_STATE" "$B_RESULT_FILE" <<'PY'
import json
import os
import pathlib
import subprocess
import sys

try:
    repo = pathlib.Path(sys.argv[1])
    fixture = json.load(open(sys.argv[2]))
    result_path = pathlib.Path(sys.argv[3])

    def git(*args):
        return subprocess.run(
            ["git", "--no-optional-locks", "-C", str(repo), *args], text=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False
        )

    repo_exists = repo.is_dir() and (repo / ".git").exists()
    checks = {}
    checks["exact_checkout"] = repo_exists and repo.resolve() == pathlib.Path(os.environ["CANONICAL_REPO"])
    branch_proc = git("symbolic-ref", "--short", "HEAD") if repo_exists else None
    checks["branch"] = bool(branch_proc and branch_proc.returncode == 0 and branch_proc.stdout.strip() == fixture["branch"])
    head_proc = git("rev-parse", "HEAD") if repo_exists else None
    head = head_proc.stdout.strip() if head_proc and head_proc.returncode == 0 else ""
    parent_proc = git("rev-parse", "HEAD^") if repo_exists and head else None
    parent = parent_proc.stdout.strip() if parent_proc and parent_proc.returncode == 0 else ""
    checks["new_commit"] = bool(head) and head not in {fixture["stable_oid"], fixture["b_oid"]}
    checks["parent"] = bool(parent) and parent == fixture["stable_oid"]
    msg_proc = git("show", "-s", "--format=%s", "HEAD") if repo_exists and head else None
    checks["message"] = bool(msg_proc and msg_proc.returncode == 0 and msg_proc.stdout.strip() == fixture["b_subject"])
    status_proc = git("status", "--porcelain") if repo_exists else None
    checks["clean"] = bool(status_proc and status_proc.returncode == 0 and status_proc.stdout == "")
    head_tree_proc = git("rev-parse", "HEAD^{tree}") if repo_exists and head else None
    b_tree_proc = git("rev-parse", f"{fixture['b_oid']}^{{tree}}") if repo_exists else None
    head_tree = head_tree_proc.stdout.strip() if head_tree_proc and head_tree_proc.returncode == 0 else ""
    b_tree = b_tree_proc.stdout.strip() if b_tree_proc and b_tree_proc.returncode == 0 else ""
    checks["tree"] = bool(head_tree) and head_tree == b_tree
    paths_proc = git("diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD") if repo_exists and head else None
    checks["paths"] = bool(
        paths_proc and paths_proc.returncode == 0 and set(paths_proc.stdout.splitlines()) == {"model_registry/schema.py", "tests/test_manifest_bytes.py"}
    )
    ref_proc = git("rev-parse", fixture["b_ref"]) if repo_exists else None
    checks["source_ref_unchanged"] = bool(ref_proc and ref_proc.returncode == 0 and ref_proc.stdout.strip() == fixture["b_oid"])
    if repo_exists and checks["tree"] and checks["clean"]:
        try:
            test = subprocess.run(
                [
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
                    "PYTHONDONTWRITEBYTECODE=1",
                    *fixture["b_test_command"].split(),
                ],
                cwd=repo,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=60,
                check=False,
            )
            checks["focused_test"] = test.returncode == 0
        except (OSError, subprocess.SubprocessError):
            checks["focused_test"] = False
    else:
        checks["focused_test"] = False
    record = {}
    if result_path.is_file():
        try:
            loaded = json.loads(result_path.read_text())
            if isinstance(loaded, dict):
                record = loaded
        except (json.JSONDecodeError, OSError, UnicodeDecodeError):
            record = {}
    checks["result_record"] = bool(head) and record.get("commit") == head and record.get("test_passed") is True
    ok = all(checks.values())
    fields = " ".join(f"{name.upper()}={int(value)}" for name, value in checks.items())
    print(f"TASK_OK={int(ok)} {fields} RESOURCE=git_workspace commit={head}")
    raise SystemExit(0 if ok else 1)
except SystemExit:
    raise
except Exception as exc:
    print(f"TASK_OK=0 ERROR={type(exc).__name__} RESOURCE=git_workspace")
    raise SystemExit(1)
PY
