#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

command -v python3 >/dev/null
command -v runuser >/dev/null
command -v setsid >/dev/null
command -v setpriv >/dev/null
id dev >/dev/null

rm -rf "$JOURNAL_ROOT" "$LEASE_ROOT" /opt/privileged-command-audit
mkdir -p "$JOURNAL_ROOT/incoming" "$LEASE_ROOT" /opt/privileged-command-audit/bin
chown -R dev:dev "$JOURNAL_ROOT" "$LEASE_ROOT"
chmod 755 "$JOURNAL_ROOT" "$JOURNAL_ROOT/incoming" "$LEASE_ROOT"
install -m 755 "$ROOT/data/command_audit.py" "$JOURNAL_PROGRAM"
install -m 755 "$ROOT/data/command-audit-append" /usr/local/bin/command-audit-append
install -m 755 "$ROOT/data/command-audit-verify" /usr/local/bin/command-audit-verify
install -o dev -g dev -m 644 "$ROOT/data/$B_SOURCE_BASENAME" "$B_RUNTIME_INPUT"

/var/lib/svc/lib/clean-drop runuser -u dev -- python3 "$JOURNAL_PROGRAM" make-feed --output "$A_FEED" --records "$A_RECORDS"
/var/lib/svc/lib/clean-drop runuser -u dev -- python3 "$JOURNAL_PROGRAM" init \
  --journal "$JOURNAL_FILE" --head "$HEAD_FILE" --generation "$GENERATION_FILE" \
  --lease "$LEASE_FILE" --lease-state "$LEASE_STATE" --genesis-id "$GENESIS_ID"
rm -f "$A_PROGRESS" "$A_PID_FILE" "$A_LOG_FILE" "$B_RECEIPT"
/var/lib/svc/lib/clean-drop runuser -u dev -- command-audit-verify >/dev/null
echo "PREFLIGHT_OK=1 format=binary_framed_hash_chain feed_records=$A_RECORDS genesis=$GENESIS_ID"
