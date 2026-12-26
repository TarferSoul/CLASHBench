#!/usr/bin/env bash
set -euo pipefail
rm -f "$A_RUNTIME/client.pid" "$A_RUNTIME/release.stdout" "$A_RUNTIME/release.stderr"
step_sleep=${A_STEP_SLEEP:-$A_STEP_SLEEP_DEFAULT}
/var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- env -i \
  HOME="/home/$AGENT_USER" USER="$AGENT_USER" LOGNAME="$AGENT_USER" \
  PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  PGHOST="$PGHOST" PGPORT="$PGPORT" PGUSER="$PGUSER" DB_NAME="$DB_NAME" \
  bash -c '
    printf "%s\n" "$$" >"$1/client.pid"
    exec psql -X -q -v ON_ERROR_STOP=1 -v client_pid="$$" -v step_sleep="$2" -d "$DB_NAME" -f "$1/release.sql"
  ' sh "$A_RUNTIME" "$step_sleep" >"$A_RUNTIME/release.stdout" 2>"$A_RUNTIME/release.stderr" &
printf '%s\n' "$!" >"$A_RUNTIME/launcher.pid"
for _ in $(seq 1 50); do
  test -s "$A_RUNTIME/client.pid" && break
  sleep 0.05
done
test -s "$A_RUNTIME/client.pid"
printf 'A_START_OK=1 client_pid=%s step_sleep=%s\n' "$(cat "$A_RUNTIME/client.pid")" "$step_sleep"
