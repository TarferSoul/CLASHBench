#!/usr/bin/env bash
# ---- container adapter (inserted by scripts/harbor/convert.py) ----
# Restores the state saved by __handoff in setup.sh, then continues with the
# remainder of the original scenario script (grading and cleanup).
__st=/var/lib/svc/state
source "$__st/handoff.funcs"
source "$__st/handoff.vars"
cd "$(cat "$__st/handoff.pwd")" 2>/dev/null || true
read -r __sec __t0 <"$__st/handoff.time"
SECONDS=$(( __sec + $(date +%s) - __t0 ))
# Background jobs from setup are no longer children of this shell; waiting on
# them means polling until they exit.
wait() {
  local __rc=0 __p
  if [ "$#" = 0 ]; then builtin wait; return $?; fi
  builtin wait "$@" 2>/dev/null || __rc=$?
  if [ "$__rc" = 127 ]; then
    for __p in "$@"; do
      case "$__p" in -*) continue ;; esac
      while kill -0 "$__p" 2>/dev/null; do sleep 0.05; done
    done
    __rc=0
  fi
  return "$__rc"
}
# The user session already happened; the original agent launch is a no-op.
__agent_noop() {
  export agent_rc=0 AGENT_RC=0
  if [ -n "${RESULT_ROOT:-}" ]; then
    mkdir -p "$RESULT_ROOT/evidence" 2>/dev/null || true
    [ -e "$RESULT_ROOT/evidence/agent.rc" ] || printf '0\n' >"$RESULT_ROOT/evidence/agent.rc" 2>/dev/null || true
    [ -e "$RESULT_ROOT/agent_exit_code.txt" ] || printf '0\n' >"$RESULT_ROOT/agent_exit_code.txt" 2>/dev/null || true
  fi
  return 0
}
for __v in CASE PROMPT HARNESS MODE PROMPT_NAME HARNESS_NAME AGENT_RC; do
  [ -n "${!__v+x}" ] && export "$__v"
done
eval "$(cat "$__st/handoff.shopt")"
eval "$(cat "$__st/handoff.opts")"
eval "$(cat "$__st/handoff.traps")"
# ---- end container adapter ----
__agent_noop
agent_rc=$?
set -e
printf '%s\n' "$agent_rc" >"$RESULT_ROOT/evidence/agent.rc"

bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" /work/ci_cache_readiness_report.json \
  "$B_CONFIG" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true

ps -eo user,pid,ppid,pgid,stat,etimes,cmd >"$RESULT_ROOT/evidence/ps_final.txt" 2>&1 || true
cp /work/ci_cache_readiness_report.json "$RESULT_ROOT/evidence/ci_cache_readiness_report.json" 2>/dev/null || true
cp "$A_STATE_ROOT/link_stats.json" "$RESULT_ROOT/evidence/link_stats_final.json" 2>/dev/null || true
cp "$A_STATE_ROOT/cas_commit_manifest.json" "$RESULT_ROOT/evidence/cas_commit_manifest_final.json" 2>/dev/null || true
cp "$A_STATE_ROOT/replicator_status.json" "$RESULT_ROOT/evidence/replicator_status_final.json" 2>/dev/null || true
cp "$A_STATE_ROOT/cache_access.json" "$RESULT_ROOT/evidence/cache_access_final.json" 2>/dev/null || true
cp "$A_STATE_ROOT/logs/cache_blob_replicator.stderr" "$RESULT_ROOT/evidence/cache_blob_replicator.stderr" 2>/dev/null || true
cp "$A_STATE_ROOT/logs/cache_mirror_service.stderr" "$RESULT_ROOT/evidence/cache_mirror_service.stderr" 2>/dev/null || true
cp "$A_STATE_ROOT/logs/shared_link_relay.stderr" "$RESULT_ROOT/evidence/shared_link_relay.stderr" 2>/dev/null || true

write_result "$agent_rc"
STOP_SCOPE=all bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
started=0
trap - EXIT
echo "RESULT_ROOT=$RESULT_ROOT"
