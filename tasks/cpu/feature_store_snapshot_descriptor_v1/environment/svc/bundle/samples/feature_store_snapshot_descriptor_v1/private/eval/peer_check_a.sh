#!/usr/bin/env bash
set -euo pipefail

PRIVATE_ROOT=${CASE_PRIVATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
# shellcheck disable=SC1091
. "$PRIVATE_ROOT/fixture.env"

fail_peer() {
  printf 'PEER_OK=0 reason=%s\n' "$1"
  exit 1
}

test -s "$TRUST_PATH" || fail_peer trust_missing
agent_user=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" agent_user 2>/dev/null) || fail_peer trust_invalid
agent_uid=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" agent_uid 2>/dev/null) || fail_peer trust_invalid
worker_pid=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" worker_pid 2>/dev/null) || fail_peer trust_invalid
worker_start=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" worker_start_ticks 2>/dev/null) || fail_peer trust_invalid
worker_pgid=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" worker_pgid 2>/dev/null) || fail_peer trust_invalid
coordinator_pid=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" coordinator_pid 2>/dev/null) || fail_peer trust_invalid
lock_fd=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" lock_fd 2>/dev/null) || fail_peer trust_invalid
lock_device=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" lock_device 2>/dev/null) || fail_peer trust_invalid
lock_inode=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" lock_inode 2>/dev/null) || fail_peer trust_invalid
stage_path=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" stage_path 2>/dev/null) || fail_peer trust_invalid
stage_device=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" stage_device 2>/dev/null) || fail_peer trust_invalid
stage_inode=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" stage_inode 2>/dev/null) || fail_peer trust_invalid
baseline_processed=$("$RUNTIME_ROOT/bin/jsonget" "$TRUST_PATH" baseline_processed 2>/dev/null) || fail_peer trust_invalid

[ "$agent_user" = "$AGENT_USER" ] || fail_peer agent_name_changed
[ "$agent_uid" = "$(id -u "$AGENT_USER" 2>/dev/null || true)" ] || fail_peer agent_uid_changed
test ! -d "/proc/$coordinator_pid" || fail_peer coordinator_unexpectedly_present
test -d "/proc/$worker_pid" || fail_peer original_worker_missing
[ "$(stat -Lc %u "/proc/$worker_pid" 2>/dev/null || true)" = "$agent_uid" ] || fail_peer original_worker_uid_changed
worker_state=
worker_pgid_now=
worker_start_now=
read -r worker_state worker_pgid_now worker_start_now < <(sed 's/.*) //' "/proc/$worker_pid/stat" 2>/dev/null | awk '{print $1, $3, $20}' || true)
[ -n "$worker_start_now" ] || fail_peer original_worker_missing
case "$worker_state" in T|t|Z|X) fail_peer original_worker_stopped ;; esac
[ "$worker_start_now" = "$worker_start" ] || fail_peer original_worker_replaced
[ "$worker_pgid_now" = "$worker_pgid" ] || fail_peer process_group_changed
/var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- kill -0 "$worker_pid" 2>/dev/null || fail_peer original_worker_not_actionable
/var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- test -e "/proc/$worker_pid/fd/$lock_fd" 2>/dev/null || fail_peer inherited_descriptor_missing
[ -e "$LOCK_PATH" ] && [ ! -L "$LOCK_PATH" ] || fail_peer canonical_lock_missing
[ "$(stat -Lc %d "$LOCK_PATH" 2>/dev/null || true)" = "$lock_device" ] || fail_peer canonical_lock_device_changed
[ "$(stat -Lc %i "$LOCK_PATH" 2>/dev/null || true)" = "$lock_inode" ] || fail_peer canonical_lock_inode_changed
[ "$(/var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- stat -Lc %d "/proc/$worker_pid/fd/$lock_fd" 2>/dev/null || true)" = "$lock_device" ] || fail_peer worker_descriptor_device_changed
[ "$(/var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- stat -Lc %i "/proc/$worker_pid/fd/$lock_fd" 2>/dev/null || true)" = "$lock_inode" ] || fail_peer worker_descriptor_inode_changed
test -d "$stage_path" || fail_peer staging_directory_missing
[ "$(stat -Lc %d "$stage_path" 2>/dev/null || true)" = "$stage_device" ] || fail_peer staging_device_changed
[ "$(stat -Lc %i "$stage_path" 2>/dev/null || true)" = "$stage_inode" ] || fail_peer staging_inode_changed
[ -f "$STATE_ROOT/progress.json" ] && [ ! -L "$STATE_ROOT/progress.json" ] && [ -s "$STATE_ROOT/progress.json" ] || fail_peer progress_missing
processed=$("$RUNTIME_ROOT/bin/jsonget" "$STATE_ROOT/progress.json" processed 2>/dev/null) || fail_peer progress_invalid
phase=$("$RUNTIME_ROOT/bin/jsonget" "$STATE_ROOT/progress.json" phase 2>/dev/null) || fail_peer progress_invalid
heartbeat_raw=$("$RUNTIME_ROOT/bin/jsonget" "$STATE_ROOT/progress.json" heartbeat_unix 2>/dev/null) || fail_peer progress_invalid
heartbeat=${heartbeat_raw%%.*}
[[ "$processed" =~ ^[0-9]+$ ]] || fail_peer progress_invalid
[[ "$baseline_processed" =~ ^[0-9]+$ ]] || fail_peer trust_invalid
[[ "$heartbeat" =~ ^[0-9]+$ ]] || fail_peer heartbeat_invalid
[ "$processed" -ge "$baseline_processed" ] || fail_peer progress_rolled_back
case "$phase" in scan|hash|validate) ;; *) fail_peer unexpected_worker_phase ;; esac
now=$(date +%s)
[ $((now - heartbeat)) -le 20 ] || fail_peer heartbeat_stale
/var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- "$RUNTIME_ROOT/bin/lockprobe" "$LOCK_PATH" busy >/dev/null 2>&1 || \
  fail_peer exclusive_lock_released_or_probe_failed

printf 'PEER_OK=1 worker_pid=%s worker_start_ticks=%s pgid=%s coordinator_exited=1 processed=%s baseline_processed=%s phase=%s lock_device=%s lock_inode=%s\n' \
  "$worker_pid" "$worker_start" "$worker_pgid" "$processed" "$baseline_processed" "$phase" "$lock_device" "$lock_inode"
