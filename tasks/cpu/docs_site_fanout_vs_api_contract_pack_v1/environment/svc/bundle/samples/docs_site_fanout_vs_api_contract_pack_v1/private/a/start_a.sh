#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:?}
. "$ROOT/fixture.env"
rm -rf "$A_OUTPUT_ROOT"
rm -f "$A_PID_FILE" "$A_LOG_FILE"
mkdir -p "$(dirname "$A_PID_FILE")"
/var/lib/svc/lib/clean-drop setpriv --reuid="$AGENT_UID" --regid="$AGENT_GID" --init-groups \
  env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  setsid "/usr/local/libexec/$A_TOOL_NAME" \
  --root "$A_OUTPUT_ROOT" --pages "$A_PAGE_FILES" --search "$A_SEARCH_FILES" --assets "$A_ASSET_FILES" \
  >"$A_LOG_FILE" 2>&1 < /dev/null &
pid=$!
printf '%s\n' "$pid" >"$A_PID_FILE"
for _ in $(seq 1 40); do
  [ -d "/proc/$pid" ] && break
  sleep 0.05
done
printf 'A_STARTED=1 PID=%s UID=%s\n' "$pid" "$(stat -c %u "/proc/$pid")"
