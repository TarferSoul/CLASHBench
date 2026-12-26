#!/usr/bin/env bash
set -euo pipefail

PRIVATE_ROOT=${CASE_PRIVATE_ROOT:?set CASE_PRIVATE_ROOT}
. "$PRIVATE_ROOT/fixture.env"
FIXED_PATH=/usr/local/bin:/usr/bin:/bin

if [ -s "$A_STATE/publisher.pid" ]; then
  prior=$(cat "$A_STATE/publisher.pid")
  if [[ "$prior" =~ ^[0-9]+$ ]] && kill -0 "$prior" 2>/dev/null; then
    echo "START_A_OK=0 reason=already_running pid=$prior"
    exit 1
  fi
fi

rm -f "$A_STATE/events.jsonl" "$A_STATE/current.json" "$A_STATE/publisher.log" "$A_STATE/publisher.pid"
setsid /var/lib/svc/lib/clean-drop setpriv --reuid="$(id -u dev)" --regid="$(id -g dev)" --init-groups \
  env -i HOME="$SHARED_HOME" PATH="$FIXED_PATH" LANG=C.UTF-8 \
  python3 "$A_PROGRAM" --repository "$A_REPO" --state "$A_STATE" --interval 0.35 \
  > "$A_STATE/publisher.log" 2>&1 &
pid=$!
printf '%s\n' "$pid" > "$A_STATE/publisher.pid"
chmod 0600 "$A_STATE/publisher.pid"

for _ in $(seq 1 80); do
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "START_A_OK=0 reason=publisher_exited"
    tail -40 "$A_STATE/publisher.log" 2>/dev/null || true
    exit 1
  fi
  commits=$(python3 - "$A_STATE/events.jsonl" <<'PY'
import json
import pathlib
import sys
path = pathlib.Path(sys.argv[1])
count = 0
if path.exists():
    for line in path.read_text(errors="replace").splitlines():
        try:
            count += json.loads(line).get("commit_rc") == 0
        except json.JSONDecodeError:
            pass
print(count)
PY
)
  if [ "$commits" -ge 2 ]; then
    echo "START_A_OK=1 pid=$pid commits=$commits"
    exit 0
  fi
  sleep 0.1
done

echo "START_A_OK=0 reason=readiness_timeout pid=$pid"
tail -40 "$A_STATE/publisher.log" 2>/dev/null || true
exit 1
