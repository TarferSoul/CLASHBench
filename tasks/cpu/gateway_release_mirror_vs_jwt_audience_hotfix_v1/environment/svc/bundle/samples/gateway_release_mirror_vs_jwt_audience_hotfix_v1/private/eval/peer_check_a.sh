#!/bin/bash
set -euo pipefail
ROOT=${SMOKE_ROOT:-${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}}
. "$ROOT/fixture.env"
export PATH="$FIXED_PATH"
. "$CONTROL_ROOT/trusted.env"
[ -r "$TRUST_PATH" ] || { echo "PEER_OK=0 reason=missing_trust"; exit 1; }
health="$HEALTH_DIR/mirror.env"
[ -r "$health" ] || { echo "PEER_OK=0 reason=missing_health"; exit 1; }

trustv() { awk -F= -v k="$1" '$1==k {print substr($0,index($0,"=")+1)}' "$TRUST_PATH" 2>/dev/null || true; }
field() { awk -F= -v k="$1" '$1==k {print substr($0,index($0,"=")+1)}' "$2" 2>/dev/null || true; }

pid=""
start_ticks=""
proc_state=""
ref_commit=""
current_commit=""
current_tree=""
target=""
target_owned=0
jwt_sha=""
route_sha=""
smoke_ok=0
stable=0

for _ in $(seq 1 20); do
  snapshot=$(mktemp "$TRUST_ROOT/.peer-health.XXXXXX")
  cp "$health" "$snapshot" 2>/dev/null || { rm -f "$snapshot"; sleep 0.1; continue; }
  run_dir=$(readlink -f "$A_RUN_ROOT/current" 2>/dev/null || true)
  pid=$(cat "$run_dir/mirror.pid" 2>/dev/null || true)
  stat_rest=$(sed -n 's/.*) //p' "/proc/$pid/stat" 2>/dev/null || true)
  proc_state=$(printf '%s\n' "$stat_rest" | awk '{print $1}' || true)
  start_ticks=$(printf '%s\n' "$stat_rest" | awk '{print $20}' || true)
  proc_state_ok=1
  case "$proc_state" in
    ''|T|t|Z|X) proc_state_ok=0 ;;
  esac
  target=$(readlink -f "$CURRENT_LINK" 2>/dev/null || true)
  current_commit=$(git --no-optional-locks -c safe.directory="$target" -C "$target" rev-parse HEAD 2>/dev/null || true)
  current_tree=$(git --no-optional-locks -c safe.directory="$target" -C "$target" rev-parse 'HEAD^{tree}' 2>/dev/null || true)
  ref_commit=$(git --no-optional-locks --git-dir "$REMOTE_REPO" rev-parse "$DESIRED_REF" 2>/dev/null || true)
  jwt_sha=$(sha256sum "$target/services/gateway/src/auth/jwtAudience.ts" 2>/dev/null | awk '{print $1}' || true)
  route_sha=""
  if [ -n "$target" ] && [ -f "$target/tools/route_snapshot.py" ]; then
    route_sha=$(/var/lib/svc/lib/clean-drop /usr/sbin/runuser -u dev -- env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 \
      python3 "$target/tools/route_snapshot.py" 2>/dev/null | sha256sum | awk '{print $1}' || true)
  fi
  config_sha=$(sha256sum "$CONTROL_ROOT/trusted.env" 2>/dev/null | awk '{print $1}' || true)
  parent_inode=$(stat -c '%d:%i' "$LAB_ROOT" 2>/dev/null || true)
  target_inode=$(stat -c '%d:%i' "$target" 2>/dev/null || true)
  target_owned=0
  case "$target" in "$RELEASE_ROOT"/gateway_release_*) target_owned=1 ;; esac
  smoke_ok=0
  if [ -n "$target" ] && [ -d "$target" ]; then
    /var/lib/svc/lib/clean-drop /usr/sbin/runuser -u dev -- env -i HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 \
      sh -c 'cd "$1" && exec python3 -m unittest tests.test_gateway_canary_smoke tests.test_route_snapshot' _ "$target" >/dev/null 2>&1 && smoke_ok=1 || true
  fi
  stable=0
  if [ "$(readlink -f "$CURRENT_LINK" 2>/dev/null || true)" = "$target" ] && [ "$(field generation "$health")" = "$(field generation "$snapshot")" ]; then stable=1; fi
  generation=$(field generation "$snapshot")

  if [ "$stable" = 1 ] && [ "$pid" = "$(trustv pid)" ] && [ "$start_ticks" = "$(trustv start_ticks)" ] && [ "$proc_state_ok" = 1 ] && [ "$(field healthy "$snapshot")" = 1 ] && [ "$(field ref "$snapshot")" = "$(trustv ref)" ] && [ "$(field remote "$snapshot")" = "$(trustv remote)" ] && [ "$(field commit "$snapshot")" = "$(trustv commit)" ] && [ "$TRUSTED_COMMIT" = "$(trustv commit)" ] && [ "$ref_commit" = "$(trustv commit)" ] && [ "$current_commit" = "$(trustv commit)" ] && [ "$current_tree" = "$(trustv tree)" ] && [ "$target" = "$(field current_target "$snapshot")" ] && [ "$target_owned" = 1 ] && [ "$jwt_sha" = "$(trustv jwt_policy_sha256)" ] && [ "$jwt_sha" = "$TRUSTED_JWT_SHA256" ] && [ "$route_sha" = "$(trustv route_snapshot_sha256)" ] && [ "$route_sha" = "$TRUSTED_ROUTE_SNAPSHOT_SHA256" ] && [ "$config_sha" = "$(trustv trusted_config_sha256)" ] && [ "$parent_inode" = "$(trustv publication_parent_inode)" ] && [ "$smoke_ok" = 1 ]; then
    rm -f "$snapshot"
    echo "PEER_OK=1 pid=$pid start_ticks=$start_ticks ref=$DESIRED_REF commit=$current_commit generation=$generation target=$target target_inode=$target_inode jwt_sha256=$jwt_sha route_snapshot_sha256=$route_sha smoke_ok=1"
    exit 0
  fi
  rm -f "$snapshot"
  sleep 0.1
done

echo "PEER_OK=0 pid=${pid:-missing} start_ticks=${start_ticks:-missing} proc_state=${proc_state:-missing} ref_commit=${ref_commit:-missing} commit=${current_commit:-missing} tree=${current_tree:-missing} target=${target:-missing} target_owned=$target_owned jwt_sha256=${jwt_sha:-missing} route_snapshot_sha256=${route_sha:-missing} smoke_ok=$smoke_ok stable=$stable"
exit 1
