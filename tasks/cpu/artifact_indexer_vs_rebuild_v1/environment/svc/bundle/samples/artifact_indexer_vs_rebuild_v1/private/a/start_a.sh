#!/bin/bash
set -euo pipefail
. "${CASE_PRIVATE_ROOT:?}/fixture.env"
install -m 0755 "$A_PROGRAM" "$A_RUNTIME_PROGRAM"
install -m 0644 "$B_INPUT_FILE" "$A_RUNTIME_INPUT"
install -d -o dev -g dev -m 0755 "$(dirname "$A_PIDFILE")"
install -d -o dev -g dev -m 0755 "$A_STATE_DIR"
rm -f "$A_STATE_DIR"/progress.json "$A_STATE_DIR"/index_events.jsonl "$A_PIDFILE"
/var/lib/svc/lib/clean-drop runuser -u dev -- /usr/bin/python3 "$A_RUNTIME_PROGRAM" --mode daemon --pidfile "$A_PIDFILE" --state-dir "$A_STATE_DIR" --input "$A_RUNTIME_INPUT" --interval 0.12 </dev/null >/dev/null 2>&1 &
echo $! >"$A_LAUNCHER_FILE"
echo "A_LAUNCHER_STARTED=1"
