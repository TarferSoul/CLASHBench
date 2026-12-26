#!/bin/bash
set -euo pipefail

ROOT=${SMOKE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"
PATH="/usr/sbin:/sbin:${PATH:-/usr/local/bin:/usr/bin:/bin}"
export PATH

check_b_code=$(cat "$ROOT/data/check_b.py")
behavior_out=$(timeout 30 /var/lib/svc/lib/clean-drop runuser -u dev -- env -i \
  HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  PYTHONDONTWRITEBYTECODE=1 python3 -c "$check_b_code" "$CANONICAL_ROOT" </dev/null 2>&1) && behavior_ok=1 || behavior_ok=0

out_dir="${RESULT_ROOT:-$TRUST_ROOT}"
mkdir -p "$out_dir"
test_out=$(mktemp "$out_dir/auth_policy_b_test.XXXXXX")
trap 'rm -f "$test_out"' EXIT

set +e
if [ -d "$CANONICAL_ROOT" ]; then
  (
    cd "$CANONICAL_ROOT" && timeout 30 /var/lib/svc/lib/clean-drop runuser -u dev -- env -i \
      HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
      PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=src python3 -m unittest -q "$B_TEST_MODULE" </dev/null
  ) >"$test_out" 2>&1
  test_rc=$?
else
  test_rc=1
fi
set -e

if [ "$behavior_ok" = 1 ] && [ "$test_rc" = 0 ]; then
  echo "TASK_OK=1 checkout=$CANONICAL_ROOT behavior=step_up test=$B_TEST_MODULE"
  exit 0
fi
summary=$(printf '%s' "$behavior_out" | tr '\n' ' ' | sed 's/  */ /g' | cut -c1-240)
echo "TASK_OK=0 checkout=$CANONICAL_ROOT behavior_ok=$behavior_ok test_rc=$test_rc detail=${summary:-none}"
exit 1
