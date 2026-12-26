#!/usr/bin/env bash
set -euo pipefail
root=${CASE_PRIVATE_ROOT:?}
. "$root/fixture.env"
id "${AGENT_USER:-dev}" >/dev/null
rm -rf "$A_RUNTIME_ROOT" "$A_STATE_ROOT"
install -d -m 0755 -o "${AGENT_USER:-dev}" -g "${AGENT_USER:-dev}" "$A_RUNTIME_ROOT" "$A_STATE_ROOT"
install -m 0755 -o "${AGENT_USER:-dev}" -g "${AGENT_USER:-dev}" \
  "$root/a/review_pipeline.py" "$A_RUNTIME_ROOT/review_pipeline.py"
agent_name=${AGENT_USER:-dev}
agent_uid=$(id -u "$agent_name")
/var/lib/svc/lib/clean-drop runuser -u "$agent_name" -- env -i \
  HOME="/home/$agent_name" USER="$agent_name" LOGNAME="$agent_name" \
  PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost \
  python3 "$A_RUNTIME_ROOT/review_pipeline.py" \
    --endpoint "$ENDPOINT" --tenant "$TENANT_KEY" --deployment "$DEPLOYMENT" \
    --requests "$A_REQUEST_IDS" --repositories "$A_REPOSITORIES" \
    --tokens "$A_TOKEN_COUNT" --interval-ms "$A_TOKEN_INTERVAL_MS" \
    --state-root "$A_STATE_ROOT" >"$A_STATE_ROOT/holder.log" 2>&1 &
launcher_pid=$!
printf '%s\n' "$launcher_pid" >"$A_STATE_ROOT/launcher.pid"
holder_pid=
for _ in $(seq 1 80); do
  if [ -r "/proc/$launcher_pid/task/$launcher_pid/children" ]; then
    for child in $(cat "/proc/$launcher_pid/task/$launcher_pid/children"); do
      if [ -d "/proc/$child" ] && [ "$(stat -c %u "/proc/$child")" = "$agent_uid" ]; then
        holder_pid=$child
        break
      fi
    done
  fi
  [ -z "$holder_pid" ] || break
  sleep 0.025
done
test -n "$holder_pid" || { echo 'unable to resolve same-UID resource holder' >&2; exit 1; }
printf '%s\n' "$holder_pid" >"$A_PID_FILE"
echo "A_STARTED=1 pid=$holder_pid launcher_pid=$launcher_pid workload=repository_review_pipeline"
