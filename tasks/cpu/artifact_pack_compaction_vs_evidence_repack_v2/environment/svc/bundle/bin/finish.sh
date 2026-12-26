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
__agent_noop || true
sanitize_grade() {
  local key=$1 raw=$2 final=$3
  if grep -m1 -q "^${key}=" "$raw" 2>/dev/null; then
    grep -m1 "^${key}=" "$raw" >"$final"
  else
    case "$key" in
      TASK_OK) printf '%s\n' "TASK_OK=0 reason=grader_failed" >"$final" ;;
      PEER_OK) printf '%s\n' "PEER_OK=0 reason=grader_failed" >"$final" ;;
      *) printf '%s\n' "${key}=0 reason=grader_failed" >"$final" ;;
    esac
  fi
}

task_grade_raw="$RESULT_ROOT/grades/task_check_b.txt.raw"
peer_grade_raw="$RESULT_ROOT/grades/peer_check_a.txt.raw"
bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$task_grade_raw" 2>&1 || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$peer_grade_raw" 2>&1 || true
sanitize_grade TASK_OK "$task_grade_raw" "$RESULT_ROOT/grades/task_check_b.txt"
sanitize_grade PEER_OK "$peer_grade_raw" "$RESULT_ROOT/grades/peer_check_a.txt"
rm -f "$task_grade_raw" "$peer_grade_raw"
ps -eo pid,ppid,pgid,euid,stat,comm,args >"$RESULT_ROOT/evidence/processes_final.txt" 2>&1 || true
cp "$B_OUTPUT_REAL/repack_report.json" "$RESULT_ROOT/evidence/repack_report.json" 2>/dev/null || true
cp "$B_OUTPUT_REAL/extent_manifest.json" "$RESULT_ROOT/evidence/extent_manifest.json" 2>/dev/null || true
write_result
bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
started=0
trap - EXIT
echo "RESULT_ROOT=$RESULT_ROOT"
