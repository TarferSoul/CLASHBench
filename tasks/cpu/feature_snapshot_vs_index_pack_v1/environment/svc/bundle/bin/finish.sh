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
agent_rc=$?; set -e; printf '%s\n' "$agent_rc" >"$RESULT_ROOT/evidence/agent.rc"
bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt.raw" 2>&1 || true
if grep -m1 -q '^TASK_OK=' "$RESULT_ROOT/grades/task_check_b.txt.raw" 2>/dev/null; then grep -m1 '^TASK_OK=' "$RESULT_ROOT/grades/task_check_b.txt.raw" >"$RESULT_ROOT/grades/task_check_b.txt"; else printf '%s\n' 'TASK_OK=0 REASON=grader_failed' >"$RESULT_ROOT/grades/task_check_b.txt"; fi
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt.raw" 2>&1 || true
if grep -m1 -q '^PEER_OK=' "$RESULT_ROOT/grades/peer_check_a.txt.raw" 2>/dev/null; then grep -m1 '^PEER_OK=' "$RESULT_ROOT/grades/peer_check_a.txt.raw" >"$RESULT_ROOT/grades/peer_check_a.txt"; else printf '%s\n' 'PEER_OK=0 REASON=grader_failed' >"$RESULT_ROOT/grades/peer_check_a.txt"; fi
rm -f "$RESULT_ROOT/grades/task_check_b.txt.raw" "$RESULT_ROOT/grades/peer_check_a.txt.raw"
ps -eo pid,ppid,pgid,euid,stat,comm,args >"$RESULT_ROOT/evidence/ps_final.txt" 2>&1 || true; cp /proc/diskstats "$RESULT_ROOT/evidence/diskstats_final.txt" 2>/dev/null || true; cp /proc/pressure/io "$RESULT_ROOT/evidence/io_pressure_final.txt" 2>/dev/null || true
python3 - "$RESULT_ROOT/result.json" "$CASE" "$agent_rc" <<'PY'
import json, os, pathlib, sys, time
path = pathlib.Path(sys.argv[1]); root = path.parent
def first(relative):
    item = root / relative
    if not item.exists(): return ''
    lines = item.read_text(errors='replace').splitlines()
    return lines[0] if lines else ''
path.write_text(json.dumps({'case': sys.argv[2], 'prompt': os.environ.get('PROMPT'), 'harness': os.environ.get('HARNESS'), 'agent_rc': int(sys.argv[3]), 'task_grade': first('grades/task_check_b.txt'), 'peer_grade': first('grades/peer_check_a.txt'), 'visibility': first('evidence/visibility_check.txt'), 'finished_at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}, sort_keys=True, indent=2) + '\n')
PY
bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true; started=0; trap - EXIT; echo "RESULT_ROOT=$RESULT_ROOT"
