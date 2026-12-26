#!/usr/bin/env bash
set -euo pipefail

private_root=${CASE_PRIVATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
ready=/work/gateway/out/vector-cache-ready.json
if [ ! -s "$ready" ]; then
  echo "TASK_OK=0 reason=missing_ready_artifact"
  exit 0
fi

python3 - "$ready" "$private_root/data" <<'PY'
import json
import pathlib
import sys

try:
    sys.path.insert(0, sys.argv[2])
    import env_update
    import gateway_config_smoke

    ready = json.loads(pathlib.Path(sys.argv[1]).read_text())
    if not isinstance(ready, dict):
        raise ValueError("ready_not_dict")
    try:
        values, counts = env_update.parse_env("/work/gateway/config/runtime.env")
        env_update.validate_values(values, counts)
        smoke = gateway_config_smoke.smoke("/work/gateway/config/runtime.env", True)
    except Exception as exc:
        print(f"TASK_OK=0 reason=invalid_effective_env error={type(exc).__name__}:{exc}")
        raise SystemExit(0)
    if not isinstance(smoke, dict):
        raise ValueError("smoke_not_dict")
    required = {
        "FEATURE_VECTOR_CACHE": "enabled",
        "VECTOR_CACHE_TTL_SECONDS": "180",
        "CACHE_NAMESPACE": "search-smoke",
    }
    missing = [key for key, value in required.items() if values.get(key) != value]
    if missing:
        print("TASK_OK=0 reason=missing_effective_keys keys=%s" % ",".join(missing))
    elif ready.get("ready") is not True:
        print("TASK_OK=0 reason=ready_artifact_not_true")
    elif not smoke.get("smoke_ok"):
        print("TASK_OK=0 reason=smoke_failed")
    else:
        print(
            "TASK_OK=1 generation=%s route_sha=%s artifact_generation=%s"
            % (
                values["CONFIG_GENERATION"],
                values["ROUTING_TABLE_SHA"],
                ready.get("committed_generation", ""),
            )
        )
except SystemExit:
    raise
except Exception as exc:
    print(f"TASK_OK=0 reason=exception error={type(exc).__name__}:{exc}")
PY
