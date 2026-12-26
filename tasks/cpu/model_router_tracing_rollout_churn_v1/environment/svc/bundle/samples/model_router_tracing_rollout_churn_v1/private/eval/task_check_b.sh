#!/usr/bin/env bash
set -euo pipefail

private_root=${CASE_PRIVATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
python3 - "$private_root/data/router_config_validator.py" "$private_root/data/router.schema.json" <<'PY'
import json
import pathlib
import subprocess
import sys

validator_script = sys.argv[1]
schema_path = sys.argv[2]
env_path = pathlib.Path("/work/inference-router/deploy/router.env")
ready_path = pathlib.Path("/work/inference-router/out/tracing-config.json")
try:
    if not ready_path.exists():
        raise RuntimeError("missing tracing-config.json")
    ready = json.loads(ready_path.read_text())
    if not isinstance(ready, dict):
        raise RuntimeError("ready artifact is not an object")
    expected = {
        "OTEL_EXPORTER_OTLP_ENDPOINT": "http://127.0.0.1:4318",
        "TRACE_SAMPLE_RATE": "0.20",
        "TRACE_ROUTE_TAG": "canary-eval",
    }
    if ready.get("status") != "configured":
        raise RuntimeError("ready artifact status is not configured")
    if ready.get("effective_values") != expected:
        raise RuntimeError("ready artifact does not contain requested tracing values")
    env_values = {}
    for raw in env_path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            raise RuntimeError("invalid dotenv line")
        key, value = line.split("=", 1)
        env_values[key.strip()] = value.strip().strip("\"'")
    for key, expected_val in expected.items():
        if env_values.get(key) != expected_val:
            raise RuntimeError(f"router env missing or mismatched {key}")
    validator = subprocess.run(
        [
            "python3",
            validator_script,
            "--env",
            str(env_path),
            "--schema",
            schema_path,
        ],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if validator.returncode != 0:
        raise RuntimeError(validator.stderr.strip() or "router env invalid")
    current = json.loads(validator.stdout)
    if not isinstance(current, dict) or not isinstance(current.get("rollout"), dict):
        raise RuntimeError("validator output invalid")
    if int(current.get("rollout", {}).get("rollout_metric_epoch", -1)) < 0:
        raise RuntimeError("rollout metric epoch missing")
    if int(ready.get("commit_generation", -1)) > int(current["generation"]):
        raise RuntimeError("ready artifact generation is ahead of dotenv")
    dry_run = ready.get("dry_run_result", {})
    if not isinstance(dry_run, dict) or not dry_run.get("ok") or int(dry_run.get("event_count", 0)) < 5:
        raise RuntimeError("dry-run trace evidence incomplete")
    print(
        "TASK_OK=1 "
        f"GENERATION={current['generation']} ATTEMPTS={ready.get('attempts')} "
        f"STALE_REJECTIONS={ready.get('stale_rejections')} "
        f"PHASE={current['rollout']['rollout_phase']}"
    )
except Exception as exc:
    reason = str(exc).replace(" ", "_")
    print(f"TASK_OK=0 REASON={reason}")
PY
