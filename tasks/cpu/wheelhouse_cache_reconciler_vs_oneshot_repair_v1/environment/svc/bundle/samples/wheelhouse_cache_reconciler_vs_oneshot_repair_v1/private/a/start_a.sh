#!/bin/bash
set -euo pipefail

: "${CASE_PRIVATE_ROOT:?CASE_PRIVATE_ROOT must point at the runtime private case}"
source "$CASE_PRIVATE_ROOT/fixture.env"

if [ -s "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "A_ALREADY_RUNNING pid=$(cat "$PID_FILE")"
  exit 0
fi

rm -f "$STATUS_FILE" "$PID_FILE" "$STATUS_DIR/reconciler.log"
mkdir -p "$STATUS_DIR"
touch "$STATUS_DIR/reconciler.log"
chown -R dev:dev "$STATUS_DIR" "$REPO_ROOT"
chmod 0644 "$STATUS_DIR/reconciler.log"
setsid /var/lib/svc/lib/clean-drop runuser -u dev -- env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  wheelhousectl controller \
  --repo "$REPO_ROOT" \
  --incoming "$REPO_ROOT/incoming" \
  --lock "$A_LOCK_PATH" \
  --status "$STATUS_FILE" \
  --pid-file "$PID_FILE" \
  --interval 0.20 \
  > "$STATUS_DIR/reconciler.log" \
  2>&1 < /dev/null &
launcher_pid=$!
printf '%s\n' "$launcher_pid" > "$STATUS_DIR/reconciler.wrapper.pid"
echo "A_STARTED launcher_pid=$launcher_pid lock=$A_LOCK_PATH user=dev"
