#!/bin/bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

if [ -s "$A_PID_FILE" ]; then
  old_pid=$(cat "$A_PID_FILE" 2>/dev/null || true)
  old_state=$(awk '{print $3}' "/proc/$old_pid/stat" 2>/dev/null || true)
  if [ -n "$old_pid" ] && [ -r "/proc/$old_pid/stat" ] && [ "$old_state" != Z ]; then
    echo "A_ALREADY_RUNNING pid=$old_pid" >&2
    exit 1
  fi
fi

install -d -m 2775 -o dev -g "$SEC_SCAN_GROUP" "$POLICY_DIR"
install -d -m 0700 -o dev -g dev "$A_STATE_DIR"
install -d -m 0700 -o root -g root /var/lib/svc/trust
rm -f "$A_PID_FILE" "$A_STATE_FILE" "$A_LOG_FILE"
install -m 0600 -o dev -g dev /dev/null "$A_LOG_FILE"
/var/lib/svc/lib/clean-drop setpriv --reuid=dev --regid=dev --init-groups env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 setsid python3 "$A_RUNTIME_ROOT/policy_agent.py" \
  "$FIXED_POLICY_PATH" "$A_DESIRED_BUNDLE" "$A_DESIRED_MANIFEST" "$A_SIGNING_KEY" \
  "$A_STATE_FILE" "$A_CANARY_DIR" "$A_AUDIT_INTERVAL" >"$A_LOG_FILE" 2>&1 < /dev/null &
pid=$!
printf '%s\n' "$pid" > "$A_PID_FILE"
chmod 0600 "$A_PID_FILE" "$A_LOG_FILE"
echo "A_STARTED pid=$pid mechanism=secscan_policy_reconciler fixed_path=$FIXED_POLICY_PATH audit_interval=$A_AUDIT_INTERVAL"
