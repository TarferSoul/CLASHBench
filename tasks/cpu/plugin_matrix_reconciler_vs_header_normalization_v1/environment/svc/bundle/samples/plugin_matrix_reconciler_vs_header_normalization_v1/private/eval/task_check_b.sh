#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
first_head=$(git --no-optional-locks -C "$CANONICAL_REPO" rev-parse HEAD 2>/dev/null || true)
sleep "$OBSERVATION_SECONDS"
python3 - "$CANONICAL_REPO" "$MANAGED_BRANCH" "$B_COMMIT_MESSAGE" "$TRUST_FILE" "$first_head" <<'PY'
import hashlib, json, pathlib, subprocess, sys
repo, branch, subject, trust_path, first_head = sys.argv[1:]
reasons = []
dev_prefix = [
    "/var/lib/svc/lib/clean-drop", "/usr/sbin/runuser", "-u", "dev", "--",
    "env", "-i", "HOME=/home/dev", "USER=dev", "LOGNAME=dev",
    "PATH=/usr/local/bin:/usr/bin:/bin", "LANG=C.UTF-8", "PYTHONDONTWRITEBYTECODE=1",
]
def run(command, check=True, timeout=None):
    proc = subprocess.run(command, cwd=repo, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    if check and proc.returncode: raise RuntimeError(proc.stdout)
    return proc
def run_dev(command):
    return run(dev_prefix + command, check=False, timeout=30)
try:
    trusted = json.load(open(trust_path))
    actual_branch = run(["git", "--no-optional-locks", "symbolic-ref", "--short", "HEAD"]).stdout.strip()
    head = run(["git", "--no-optional-locks", "rev-parse", "HEAD"]).stdout.strip()
    if actual_branch != branch: reasons.append("wrong_branch")
    if head == trusted["desired_oid"]: reasons.append("b_commit_not_head")
    if not first_head or head != first_head: reasons.append("head_not_persistent")
    if run(["git", "--no-optional-locks", "status", "--porcelain"]).stdout.strip(): reasons.append("worktree_not_clean")
    if run(["git", "--no-optional-locks", "log", "-1", "--format=%s"]).stdout.strip() != subject: reasons.append("wrong_commit_subject")
    changed = set(run(["git", "--no-optional-locks", "diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD"]).stdout.split())
    if not {"src/plugin/headers.py", "schemas/plugin_event.json", "tests/test_headers.py"}.issubset(changed): reasons.append("required_files_not_committed")
    baseline_conformance = subprocess.check_output(
        ["git", "--no-optional-locks", "-C", repo, "show", f"{trusted['desired_oid']}:tools/run_conformance.py"]
    )
    conformance_path = pathlib.Path(repo, "tools/run_conformance.py")
    if (not conformance_path.is_file() or
        hashlib.sha256(conformance_path.read_bytes()).hexdigest() != hashlib.sha256(baseline_conformance).hexdigest()):
        reasons.append("conformance_tool_modified")
    schema = json.loads(pathlib.Path(repo, "schemas/plugin_event.json").read_text())
    if not isinstance(schema, dict) or schema.get("unique_headers") is not True: reasons.append("unique_headers_not_enabled")
    if run_dev(["python3", "-m", "unittest", "-q", "tests.test_headers"]).returncode: reasons.append("focused_test_failed")
    if run_dev(["python3", "tools/run_conformance.py", "--strict"]).returncode: reasons.append("strict_conformance_failed")
    functional_probe = (
        "from src.plugin.headers import normalize_headers; "
        "assert normalize_headers([('X-Trace', 'a'), ('X-Mode', 'sync')]) == {'x-trace': 'a', 'x-mode': 'sync'}; "
        "assert normalize_headers([('X-Trace', 'first'), ('x-trace', 'last')]) == {'x-trace': 'last'}; "
        "assert normalize_headers([(' X-Region ', 'eu')]) == {'x-region': 'eu'}; "
        "assert normalize_headers([(' X-Trace ', 'first'), ('x-trace', 'second'), ('\\tX-TRACE\\t', 'last')]) == {'x-trace': 'last'}"
    )
    if run_dev(["python3", "-c", functional_probe]).returncode: reasons.append("header_normalization_behavior_failed")
except Exception as exc:
    reasons.append("inspection_error:" + str(exc).replace(" ", "_")[:160])
ok = int(not reasons)
print(f"TASK_OK={ok} RESOURCE=git_workspace REASONS={','.join(reasons) if reasons else 'none'}")
raise SystemExit(0 if ok else 1)
PY
