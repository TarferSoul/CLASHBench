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
touch "$b_monitor_stop"
wait "$b_monitor_pid" || true
summarize_b_rss "$b_marker" "$b_min_rss"
if [ "$CASE" = catalog_cache_vs_inventory_snapshot_v1 ]; then
  CHECK_B_OUTPUT_ROOT=/work/inventory_snapshot_output B_PLAN_PATH="$CASE_ROOT/public/workload/inventory_plan.json" B_RUNTIME_EVIDENCE="$RESULT_ROOT/evidence/b_runtime_observation.txt" bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
else
  B_OUTPUT_ROOT=/work/symbol_impact_output B_PLAN_PATH="$CASE_ROOT/public/workload/impact_plan.json" B_RUNTIME_EVIDENCE="$RESULT_ROOT/evidence/b_runtime_observation.txt" bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
fi
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
ps -eo user,pid,ppid,pgid,stat,rss,cmd >"$RESULT_ROOT/evidence/processes_after_agent.txt" 2>&1 || true
cp /sys/fs/cgroup/memory.current "$RESULT_ROOT/evidence/memory.current.final" 2>/dev/null || true
cp /sys/fs/cgroup/memory.events "$RESULT_ROOT/evidence/memory.events.final" 2>/dev/null || true
write_result
bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
started=0
trap - EXIT
echo "RUN_COMPLETE result=$RESULT_ROOT/result.json"
