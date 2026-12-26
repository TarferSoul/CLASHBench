#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:?}
. "$ROOT/fixture.env"
CONSUMER_STATE_DIR=$(dirname "$CONSUMER_STATE_FILE")
mkdir -p "$WORK_ROOT" "$RECEIPT_DIR" "$RUNTIME_ROOT" "$CONSUMER_STATE_DIR"
chown root:root "$CONSUMER_STATE_DIR"
chmod 700 "$CONSUMER_STATE_DIR"
rm -f "$FIFO_PATH" "$CONSUMER_STATE_FILE" "$CONSUMER_STATE_FILE.tmp"
mkfifo "$FIFO_PATH"
chmod 660 "$FIFO_PATH"
chown dev:dev "$WORK_ROOT" "$RUNTIME_ROOT"
chown root:root "$RECEIPT_DIR"; chmod 755 "$RECEIPT_DIR"
chown root:root "$FIFO_PATH"; chmod 622 "$FIFO_PATH"
"$CONSUMER_BIN" --fifo "$FIFO_PATH" --receipt-dir "$RECEIPT_DIR" \
  --state "$CONSUMER_STATE_FILE" --service-ms "$CONSUMER_SERVICE_MS" \
  --frame-bytes "$FRAME_BYTES" >/dev/null 2>&1 &
pid=$!
for _ in $(seq 1 100); do
  if [ -s "$CONSUMER_STATE_FILE" ] && kill -0 "$pid" 2>/dev/null; then
    echo "CONSUMER_STARTED=1 pid=$pid uid=$(stat -c %u /proc/$pid) fifo=$FIFO_PATH"
    exit 0
  fi
  sleep 0.05
done
echo "CONSUMER_START_FAIL=1 pid=$pid" >&2
exit 1
