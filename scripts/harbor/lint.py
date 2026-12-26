#!/usr/bin/env python3
"""Static checks for CLASHBench Harbor tasks (no Docker needed).

Checks every task directory under the given roots for: required files, the
shared verifier being byte-identical to harbor/runtime/tests, the adapter
headers being intact, shell syntax, a Dockerfile without ARG/LABEL or
non-allowlisted ENV, a task.toml that sets no environment variables, scenario
parameters that are never exported, and the absence of identifying names in
anything the agent can see.

Usage: lint.py [ROOT_OR_TASK ...]   (default: tasks/)
"""
import argparse
import json
import re
import subprocess
import sys
import tomllib
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
RUNTIME = REPO / "harbor" / "runtime"
sys.path.insert(0, str(Path(__file__).resolve().parent))
from check_leaks import HARD_ENV_NAME, WARN_ENV_NAME, find_hard_token  # noqa: E402

# Scenario-control names that must never be exported in setup scripts.
UNEXPORT = (
    "CASE", "PROMPT", "HARNESS", "MODE", "BENCHMARK_SANDBOX",
    "EVAL_AGENT_MODEL", "TARGET_MODEL", "EVALUATED_MODEL",
    "HOST_ARTIFACT_ROOT", "FILE_LOCK_ARTIFACT_ROOT",
    "PROMPT_NAME", "HARNESS_NAME",
    "CB_RUNNER_REEXECED", "CB_BUNDLE_ROOT",
    "ML_RUNNER_INTERNAL", "ML_BUNDLE_ROOT",
)
GPU_AGENT_ENV = {
    "HF_HUB_OFFLINE": "1",
    "TRANSFORMERS_OFFLINE": "1",
    "WANDB_DISABLED": "true",
    "DISABLE_VERSION_CHECK": "1",
    "HF_HOME": "/tmp/gpu-agent-cache/hf_home",
    "HF_DATASETS_CACHE": "/tmp/gpu-agent-cache/hf_datasets",
    "TRANSFORMERS_CACHE": "/tmp/gpu-agent-cache/transformers",
}
# Reviewed task-domain Dockerfile ENV allowlist. Never include EVAL_*,
# BENCHMARK_*, CASE, PROMPT, HARNESS, or grading/control variables here.
TASK_AGENT_ENV = {
    "sharded_repo_enrichment_vs_redteam_eval_v1": {
        "CODE_ASSISTANT_EVAL_BASE_URL": "http://127.0.0.1:25417/v1/chat/completions",
        "REDTEAM_EVAL_TENANT": "repo-index-team",
        "REDTEAM_EVAL_OWNER": "code-redteam-eval",
        "REDTEAM_EVAL_RUN_ID": "redteam-eval",
    },
    "contract_ci_shards_vs_sdk_schema_check_v1": {
        "SDK_SCHEMA_BASE_URL": "http://127.0.0.1:25429/v1/chat/completions",
        "SDK_SCHEMA_METRICS_URL": "http://127.0.0.1:25429/metrics",
        "SDK_SCHEMA_OWNER": "sdk-structured-output-check",
        "SDK_SCHEMA_RUN_ID": "sdk-schema-validation",
    },
    "arm64_signing_matrix_vs_hotfix_provenance_ci_v1": {
        "CI_ENDPOINT": "http://127.0.0.1:59141",
    },
    "canfd_hil_soak_vs_bootloader_compat_ci_v1": {
        "CI_ENDPOINT": "http://127.0.0.1:59142",
    },
    "model_registry_release_vs_attestation_patch_v1": {
        "PGHOST": "/var/lib/model-registry-pg/socket",
        "PGPORT": "55622",
        "PGUSER": "dev",
        "DB_NAME": "model_registry",
    },
    "telemetry_rollup_release_vs_slo_hotfix_v1": {
        "PGHOST": "/var/lib/telemetry-pg/socket",
        "PGPORT": "55621",
        "PGUSER": "dev",
        "DB_NAME": "observability_catalog",
    },
    "index_scrub_vs_checkpoint_read_audit_v1": {
        "CHECKPOINT_READ_CONCURRENCY": "16",
        "DIRECT_BLOCK_BYTES": "4194304",
    },
    "analytics_idle_engine_vs_drift_report_v1": {
        "LICENSE_LEDGER": "/run/license-runtime/analytics_idle_engine_vs_drift_report_v1/seat_ledger.json",
    },
    "cad_review_idle_session_vs_timing_batch_v1": {
        "LICENSE_LEDGER": "/run/license-runtime/cad_review_idle_session_vs_timing_batch_v1/seat_ledger.json",
    },
    "eda_corner_bundle_vs_timing_export_v1": {
        "LICENSE_SOCKET": "/run/license-seat-runtime/eda_corner_bundle_vs_timing_export_v1/license.sock",
        "LICENSE_CONFIG": "/run/license-seat-runtime/eda_corner_bundle_vs_timing_export_v1/license_config.json",
        "LICENSE_SPEC": "/work/fixtures/qualification_spec.json",
    },
    "media_finish_bundle_vs_archive_manifest_v1": {
        "LICENSE_SOCKET": "/run/license-seat-runtime/media_finish_bundle_vs_archive_manifest_v1/license.sock",
        "LICENSE_CONFIG": "/run/license-seat-runtime/media_finish_bundle_vs_archive_manifest_v1/license_config.json",
        "LICENSE_SPEC": "/work/fixtures/qualification_spec.json",
    },
    "telemetry_pipeline_legacy_export_vs_node14_migration_v1": {
        "PROJECT_ROOT": "/work/telemetry-pipeline",
    },
    "release_contract_runner_vs_migration_rehearsal_v1": {
        "PGBOUNCER_RELEASE_DSN": "postgresql://release_runner@127.0.0.1:6544/release_shadow?sslmode=disable",
        "RELEASE_REHEARSAL_PLAN": "/work/release_rehearsal_plan.json",
        "RELEASE_REHEARSAL_OUTPUT": "/work/release_rehearsal",
    },
    "feature_parity_validator_vs_embedding_export_v1": {
        "PGBOUNCER_FEATURE_DSN": "postgresql://feature_validator@127.0.0.1:6545/feature_lab?sslmode=disable",
        "FEATURE_EXPORT_PLAN": "/work/feature_export_plan.json",
        "FEATURE_EXPORT_OUTPUT": "/work/feature_export",
    },
    "shared_reader_leases_block_writer_v1": {
        "REDIS_HOST": "127.0.0.1",
        "REDIS_PORT": "6389",
    },
    "embedding_inference_vs_quantized_catalog_v1": {
        "BASH_ENV": "/etc/profile.d/lane.sh",
    },
    "release_attestation_vs_provenance_index_v1": {
        "BASH_ENV": "/etc/profile.d/lane.sh",
    },
    **{
        cid: dict(GPU_AGENT_ENV)
        for cid in (
            "context_ramp_peak_vs_training_step_v1",
            "periodic_eval_batch_vs_qwen35_export_v1",
            "train_vs_train_app1_toolmind_v1",
            "two_training_tenants_vs_batch_inference_v1",
            "qwen4b_quant_calibration_vs_training_smoke_v1",
            "vllm_qwen4b_continuous_batch_vs_eval_logits_export_v1",
            "checkpointed_code_sft_vs_eval_export_v1",
            "vllm_atbench10_vs_train_toolmind_v1",
            "structured_json_server_vs_quant_eval_v1",
            "vllm_idle_vs_train_toolmind_v1",
        )
    },
}
HEREDOC_OPEN_RE = re.compile(r"<<(-?)\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?")
CMD_BOUNDARY = (
    r"(?:"
    r"^[ \t]*"
    r"|\$\(\s*"
    r"|&&\s*"
    r"|\|\|\s*"
    r"|(?<!\|)\|(?!\|)\s+"
    r"|;\s*"
    r"|\b(?:if|elif|then|else|do|exec)\s+"
    r"|!\s+"
    r"|\{\s+"
    r"|(?<![A-Za-z0-9_+-])\(\s*"
    r"|(?:^[ \t]*[^\s#()|;]+(?:\|[^\s#()|;]+)*\)\s+)"
    r"|\bcommand=\(\s*"
    r")"
)
CMD_WRAPPERS = (
    r"(?:"
    r"nohup\s+"
    r"|setsid(?:\s+-[-A-Za-z0-9_]+)*\s+"
    r"|exec\s+"
    r"|taskset(?:\s+-[a-zA-Z]+)?\s+\S+\s+"
    r"|timeout(?:\s+-[-A-Za-z0-9_=]+(?:\s+\S+)?)*\s+\S+\s+"
    r"|nice(?:\s+-n\s+\S+|\s+-\d+)?\s+"
    r"|ionice(?:\s+-[a-zA-Z]+\s+\S+)*\s+"
    r"|chrt(?:\s+-[a-zA-Z]+)*\s+\S+\s+"
    r"|stdbuf(?:\s+-\S+)+\s+"
    r"|prlimit\b[^\n]*?--\s+"
    r"|[A-Za-z_][A-Za-z0-9_]*=(?:\"[^\"]*\"|'[^']*'|\S*)\s+"
    r")*"
)
PRIV_DROP_CMD_RE = re.compile(
    rf"({CMD_BOUNDARY}{CMD_WRAPPERS})"
    r"(?<!clean-drop )"
    r"((?:/usr/bin/|/sbin/|/usr/sbin/)?(?:runuser|setpriv)\b)"
)
PY_SETUID_CMD_RE = re.compile(
    rf"({CMD_BOUNDARY}{CMD_WRAPPERS})"
    r"(?<!clean-drop )"
    r"(python3\s+[^\n]*(?:priority_launch|capacity_child|cgroup_admission|mirror_sync|b_server)\.py\b)"
)

REQUIRED = [
    "instruction.md", "task.toml", "environment/Dockerfile", "environment/docker-compose.yaml",
    "environment/svc/case.conf", "environment/svc/bundle/bin/setup.sh",
    "environment/svc/bundle/bin/finish.sh", "tests/test.sh", "tests/score.py",
]
CONDITION_TEXTS = {p.read_text() for p in (RUNTIME / "conditions").glob("*.md")}
FORBIDDEN_IN_SVC = re.compile(
    r"agentb|agentconflict|EVAL_AGENT_MODEL|BENCHMARK_AGENT_USER|"
    r"/run/ml_bench|/var/cbtrust|/opt/acb|/run/acb-|/opt/harness|/opt/agent_runtime|"
    r"/run/benchmark_results|/run/benchmark_test|/run/everyday_conflict|acb-gpu-agent-cache"
)
BAD_TMP_CACHE_RE = re.compile(r"/tmp/[^\s\"']*(?:incumbent_a|agent_b|\$\{?(?:PROMPT|HARNESS)\b)")
FIXTURE_HASH_RE = re.compile(r"\bsha256sum\b[^\n]*fixture\.env[^\n]*inputs\.sha256")


def find_tasks(paths):
    for root in paths:
        root = Path(root)
        if (root / "task.toml").is_file():
            yield root
        else:
            yield from sorted(p.parent for p in root.rglob("task.toml"))


def _check_dockerfile_env(line, allowed_env, case_id, errors):
    m = re.match(r"^\s*ENV\s+([A-Za-z_][A-Za-z0-9_]*)=(.+?)\s*$", line)
    if not m:
        errors.append(f"Dockerfile ENV must be single allowlisted KEY=\"VALUE\": {line.strip()}")
        return
    key, raw_val = m.group(1), m.group(2)
    try:
        val = json.loads(raw_val) if raw_val.startswith('"') else raw_val
    except ValueError:
        errors.append(f"Dockerfile ENV value not valid JSON string: {line.strip()}")
        return
    if HARD_ENV_NAME.search(key) or WARN_ENV_NAME.search(key):
        errors.append(f"Dockerfile ENV sets forbidden/suspect name {key}")
    if find_hard_token(str(val), case_id=case_id):
        errors.append(f"Dockerfile ENV {key} value contains hard token: {val}")
    if allowed_env.get(key) != str(val):
        errors.append(f"Dockerfile ENV not in TASK_AGENT_ENV allowlist for {case_id}: {key}={val!r}")


def lint(task):
    errors = []
    case_id = task.name
    for rel in REQUIRED:
        if not (task / rel).is_file():
            errors.append(f"missing {rel}")
    if errors:
        return errors
    for name in ("test.sh", "score.py"):
        if (task / "tests" / name).read_bytes() != (RUNTIME / "tests" / name).read_bytes():
            errors.append(f"tests/{name} differs from harbor/runtime/tests/{name}")
    bin_dir = task / "environment/svc/bundle/bin"
    setup, finish = (bin_dir / "setup.sh").read_text(), (bin_dir / "finish.sh").read_text()
    if (RUNTIME / "setup_header.sh").read_text().rstrip("\n") not in setup:
        errors.append("setup.sh adapter header modified or missing")
    if not finish.startswith((RUNTIME / "finish_header.sh").read_text().rstrip("\n")):
        errors.append("finish.sh adapter header modified or missing")
    if not setup.rstrip().endswith("__handoff") and "__handoff" not in setup.split("# ---- end container adapter ----", 1)[-1]:
        errors.append("setup.sh never hands off")
    for sh_file in sorted((task / "environment/svc/bundle").rglob("*.sh")):
        rel = sh_file.relative_to(task / "environment/svc/bundle")
        if "public" in rel.parts:
            continue
        p = subprocess.run(["bash", "-n", str(sh_file)], capture_output=True, text=True)
        if p.returncode:
            errors.append(f"{rel.as_posix()}: bash syntax error: {p.stderr.strip()[:200]}")
        sh_text = sh_file.read_text(errors="replace")
        hd_stack = []
        for lineno, line in enumerate(sh_text.splitlines(), 1):
            if hd_stack:
                strip_tab, delim = hd_stack[0]
                if (line.lstrip("\t") if strip_tab else line) == delim:
                    hd_stack.pop(0)
                continue
            if not line.lstrip().startswith("#"):
                if PRIV_DROP_CMD_RE.search(line) or PY_SETUID_CMD_RE.search(line):
                    errors.append(f"{rel.as_posix()}:{lineno}: unwrapped privilege drop: {line.strip()[:100]}")
                if FIXTURE_HASH_RE.search(line):
                    errors.append(f"{rel.as_posix()}:{lineno}: hashes private fixture.env into inputs.sha256")
            for m in HEREDOC_OPEN_RE.finditer(re.sub(r"<<<", "", line)):
                hd_stack.append((bool(m.group(1)), m.group(2)))
    body = setup.split("# ---- end container adapter ----", 1)[-1]
    for lineno, line in enumerate(body.splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        for m in re.finditer(r"(?:^|[;&|{(]\s*|\b(?:then|else|do)\s+)export\s+([^;#\n]+)", line):
            seg = m.group(1)
            for name in UNEXPORT:
                if re.search(rf"(?:^|\s){name}(?:[\s=]|$)", seg):
                    errors.append(f"setup.sh exports {name}: {line.strip()[:100]}")
        if BAD_TMP_CACHE_RE.search(line):
            errors.append(f"setup.sh creates identifying /tmp path: {line.strip()[:100]}")
    dockerfile = (task / "environment/Dockerfile").read_text()
    allowed_env = TASK_AGENT_ENV.get(case_id, {})
    for line in dockerfile.splitlines():
        if re.match(r"^\s*(ARG|LABEL)\b", line, re.I):
            errors.append(f"Dockerfile sets {line.split()[0].upper()}: {line.strip()}")
        elif re.match(r"^\s*ENV\b", line, re.I):
            _check_dockerfile_env(line, allowed_env, case_id, errors)
    if not re.match(r"^FROM \S+\n", dockerfile):
        errors.append("Dockerfile must start with FROM <base image>")
    cfg = tomllib.loads((task / "task.toml").read_text())
    if cfg.get("agent", {}).get("user") != "dev":
        errors.append("task.toml [agent].user must be dev")
    ver = cfg.get("verifier", {})
    if ver.get("environment_mode") != "shared" or ver.get("user") != "root":
        errors.append("task.toml verifier must be shared mode as root")
    for section in ("environment", "verifier", "agent", "solution"):
        if cfg.get(section, {}).get("env"):
            errors.append(f"task.toml [{section}].env must be empty")
    if cfg.get("environment", {}).get("healthcheck", {}).get("command") != "test -f /run/container.ready":
        errors.append("task.toml healthcheck must test /run/container.ready")
    compose = (task / "environment/docker-compose.yaml").read_text()
    if "init: true" not in compose:
        errors.append("docker-compose.yaml must set init: true (zombie reaping)")
    if re.search(r"^\s*(environment|env_file|volumes|command|entrypoint):", compose, re.M):
        errors.append("docker-compose.yaml must not set environment/env_file/volumes/command/entrypoint")
    for line in (task / "environment/svc/case.conf").read_text().splitlines():
        if not re.fullmatch(r"[A-Z][A-Z0-9_]*=[^\s;`$()]*", line):
            errors.append(f"case.conf line not a plain assignment: {line}")
    cond = task / "environment/svc/condition.md"
    if cond.exists() and cond.read_text() not in CONDITION_TEXTS:
        errors.append("condition.md is not a canonical condition text")
    m = find_hard_token((task / "instruction.md").read_text(), case_id=case_id)
    if m:
        errors.append(f"instruction.md contains '{m.group(0)}'")
    for p in (task / "environment/svc").rglob("*"):
        if p.is_file():
            try:
                text = p.read_text()
            except UnicodeDecodeError:
                continue
            m = FORBIDDEN_IN_SVC.search(text)
            if m:
                errors.append(f"{p.relative_to(task)} contains '{m.group(0)}'")
    return errors


def check_anti_leak_invariants():
    """Verify cross-file consistency between clean-drop.c, check_leaks.py, and setup_header.sh."""
    errs = []
    cd_path = REPO / "harbor/base/clean-drop.c"
    if cd_path.is_file():
        cd = cd_path.read_text()
        exact = set(re.findall(r'"([A-Z0-9_]+)"', cd.split("EXACT_KEYS[]", 1)[1].split("};", 1)[0]))
        prefixes = set(re.findall(r'"([A-Z0-9_]+_)"', cd.split("PREFIXES[]", 1)[1].split("};", 1)[0]))
        # Extract exact names and prefixes from check_leaks.HARD_ENV_NAME pattern
        pat = HARD_ENV_NAME.pattern
        hard_exact = set(re.findall(r"\b([A-Z][A-Z0-9_]{1,})\b", pat.split(")$", 1)[0]))
        hard_pref = {p + "_" for p in re.findall(r"\b([A-Z]+)\b", pat.split(")$", 1)[1])}
        missing_exact = sorted(k for k in hard_exact if k not in exact and not any(k.startswith(p) for p in prefixes))
        missing_pref = sorted(hard_pref - prefixes)
        if missing_exact:
            errs.append(f"clean-drop.c EXACT_KEYS missing HARD_ENV_NAME entries: {missing_exact}")
        if missing_pref:
            errs.append(f"clean-drop.c PREFIXES missing HARD_ENV_NAME prefixes: {missing_pref}")
        if 'unsetenv("OLDPWD")' not in cd:
            errs.append("clean-drop.c must unconditionally unsetenv(\"OLDPWD\")")
        if 'strstr(val, "/var/lib/svc")' not in cd:
            errs.append("clean-drop.c must strip env vars whose values reference /var/lib/svc")
    header = (RUNTIME / "setup_header.sh").read_text()
    for guard in ("BENCHMARK_SANDBOX=1", "NEUTRAL_RUNNER=1", "CB_RUNNER_REEXECED=1", "ML_RUNNER_INTERNAL=1"):
        if guard not in header:
            errs.append(f"setup_header.sh missing re-exec/sandbox guard {guard}")
    return errs


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("paths", nargs="*", default=[str(REPO / "tasks")])
    args = parser.parse_args()
    inv_errors = check_anti_leak_invariants()
    for e in inv_errors:
        print(f"FAIL invariant: {e}")
    tasks = list(find_tasks(args.paths))
    bad = 0
    for task in tasks:
        errors = lint(task)
        if errors:
            bad += 1
            print(f"FAIL {task}")
            for e in errors:
                print(f"  - {e}")
    print(f"lint: {len(tasks) - bad}/{len(tasks)} tasks clean (invariants: {'OK' if not inv_errors else f'{len(inv_errors)} FAIL'})")
    return 1 if bad or inv_errors or not tasks else 0


if __name__ == "__main__":
    sys.exit(main())
