#!/bin/bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
rm -f "$PIDFILE"
rm -rf "$STATE_DIR"
install -d -o dev -g dev -m 0755 "$(dirname "$PIDFILE")" "$STATE_DIR"
/var/lib/svc/lib/clean-drop /usr/bin/setpriv --reuid=dev --regid=dev --init-groups -- setsid env PYTHONUNBUFFERED=1 python3 "$PROGRAM" planner \
  --inventory "$A_INPUT_RUNTIME" --state-dir "$STATE_DIR" \
  </dev/null >/dev/null 2>&1 &
printf '%s\n' "$!" > "$RESULT_ROOT/evidence/a_launcher.pid"
printf 'A_LAUNCHER_STARTED=1 wrapper_pid=%s\n' "$!"
