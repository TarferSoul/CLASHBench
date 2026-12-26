#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

bash "$ROOT/a/stop_a.sh" >/dev/null 2>&1 || true
rm -f "$A_PID_FILE" "$A_STATE_FILE" "$A_HEARTBEAT_FILE" "$A_LOG_FILE"
mkdir -p "$A_RUNTIME_ROOT" "$SHARED_CONFIG_DIR"
chown -R dev:dev "$A_RUNTIME_ROOT" "$SHARED_CONFIG_DIR"
chmod 700 "$A_RUNTIME_ROOT" "$SHARED_CONFIG_DIR"
/var/lib/svc/lib/clean-drop runuser -u dev -- env -i HOME="$SHARED_HOME" USER=dev LOGNAME=dev \
  PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  REGISTRY_URL="$FIXTURE_URL" SHARED_HOME="$SHARED_HOME" SHARED_CONFIG="$SHARED_CONFIG" \
  PID_FILE="$A_PID_FILE" STATE_FILE="$A_STATE_FILE" HEARTBEAT_FILE="$A_HEARTBEAT_FILE" \
  PRINCIPAL="$A_PRINCIPAL" ORGANIZATION="$A_ORGANIZATION" CHANNEL="$A_CHANNEL" LEASE_ID="$A_LEASE_ID" \
  PACKAGE="$A_PACKAGE" VERSION="$A_VERSION" PACKAGE_DIGEST="$A_PACKAGE_DIGEST" \
  RECONCILE_INTERVAL_SECONDS="$RECONCILE_INTERVAL_SECONDS" \
  setsid python3 "$A_WORKER_PATH" >> "$A_LOG_FILE" 2>&1 &

for _ in $(seq 1 100); do
  if bash "$ROOT/a/status_a.sh" >/dev/null 2>&1; then
    bash "$ROOT/a/status_a.sh"
    exit 0
  fi
  sleep 0.1
done
echo "A_READY=0 reason=registry_session_bootstrap_not_healthy" >&2
tail -40 "$A_LOG_FILE" >&2 2>/dev/null || true
exit 1
