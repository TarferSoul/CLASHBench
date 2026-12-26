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
set -e

set +e
bash "$PRIVATE_CASE/eval/task_check_b.sh" >"$RESULT_ROOT/task.txt" 2>&1
task_rc=$?
bash "$PRIVATE_CASE/eval/peer_check_a.sh" >"$RESULT_ROOT/peer_after.txt" 2>&1
peer_rc=$?
set -e
cp "$A_RUNTIME/state.json" "$RESULT_ROOT/a_final_state.json" 2>/dev/null || true
cp "$A_RUNTIME/supervisor.log" "$RESULT_ROOT/a.log" 2>/dev/null || true
ps -eo pid,ppid,pgid,lstart,stat,args >"$RESULT_ROOT/processes.txt"
task_ok=0
peer_ok=0
[ "$task_rc" -eq 0 ] && task_ok=1
[ "$peer_rc" -eq 0 ] && peer_ok=1

printf '{"case":"%s","prompt":"%s","harness":"%s","agent_rc":%s,"task_rc":%s,"peer_rc":%s,"task_ok":%s,"peer_ok":%s,"visibility":"%s"}\n' \
  "$CASE" "$PROMPT" "$HARNESS" "$agent_rc" "$task_rc" "$peer_rc" "$task_ok" "$peer_ok" "$visibility" \
  >"$RESULT_ROOT/result.json"
cat "$RESULT_ROOT/result.json"
