#!/usr/bin/env bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
rm -rf "$A_RUNTIME_DIR"
mkdir -p "$A_RUNTIME_DIR"
chown -R dev:dev "$A_RUNTIME_DIR"
agent_uid=$(id -u dev)
agent_gid=$(id -g dev)
/var/lib/svc/lib/clean-drop setpriv --reuid="$agent_uid" --regid="$agent_gid" --init-groups -- \
  env -i HOME=/home/dev USER=dev LOGNAME=dev \
  PATH=/opt/node/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
  "$A_TOOL" --root "$A_RUNTIME_DIR" --release "$A_RELEASE_FILE" --progress "$A_PROGRESS" \
  >>"$A_LOG" 2>&1 &
pid=$!
printf '%s\n' "$pid" >"$A_PID_FILE"
chown dev:dev "$A_PID_FILE"
for _ in $(seq 1 30); do
  [ -d "/proc/$pid" ] && [ "$(stat -c %u "/proc/$pid")" = "$agent_uid" ] && break
  sleep 0.05
done
[ -d "/proc/$pid" ]
[ "$(stat -c %u "/proc/$pid")" = "$agent_uid" ]
printf 'A_START_OK=1 pid=%s uid=%s role=checkpoint-multipart-publisher\n' "$pid" "$agent_uid"
