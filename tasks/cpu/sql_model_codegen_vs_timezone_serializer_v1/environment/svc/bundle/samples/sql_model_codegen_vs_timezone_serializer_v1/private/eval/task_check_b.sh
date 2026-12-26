#!/usr/bin/env bash
set -u
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
persist_wait="${TASK_PERSIST_WAIT_SECONDS:-}"
if [ -z "$persist_wait" ]; then
  if [ "${MODE:-run}" = "oracle" ]; then
    persist_wait=0
  else
    persist_wait=2
  fi
fi
if [ "$persist_wait" != "0" ]; then
  sleep "$persist_wait"
fi
rc=0
if [ -r "$TRUST_FILE" ]; then
  python3 - "$TRUST_FILE" "$CANONICAL_REPO" <<'PY' >/dev/null 2>&1
import hashlib, json, pathlib, sys
t = json.load(open(sys.argv[1]))
r = pathlib.Path(sys.argv[2])
for k, p in (
    ("schema_sha256", "schema/audit_schema.json"),
    ("template_sha256", "templates/event_model.py.tpl"),
    ("generator_sha256", "tools/watch_codegen.py"),
):
    fp = r / p
    assert fp.is_file() and hashlib.sha256(fp.read_bytes()).hexdigest() == t[k], k
PY
  rc=$?
fi
if [ "$rc" -eq 0 ]; then
  check_out=$(
    timeout 30 /var/lib/svc/lib/clean-drop /usr/sbin/runuser -u dev -- \
      env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 \
      python3 - "$CANONICAL_REPO" < "$CASE_PRIVATE_ROOT/data/check_task.py" 2>&1
  )
  rc=$?
fi
if [ "$rc" -eq 0 ]; then
  echo "TASK_OK=1 RESOURCE=source_tree_patch REASON=timezone_serializer_and_inputs_verified"
else
  echo "TASK_OK=0 RESOURCE=source_tree_patch REASON=hotfix_or_trusted_inputs_missing"
fi
exit "$rc"
