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
printf '%s\n' "$agent_rc" >"$RESULT_ROOT/evidence/agent_exit_code.txt"

bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
ps -eo pid,ppid,pgid,euid,stat,comm,args >"$RESULT_ROOT/evidence/processes_final.txt" 2>&1 || true
python3 - "$RESULT_ROOT/result.json" "$CASE" "$PROMPT" "$HARNESS" "$agent_rc" <<'PY'
import json, pathlib, re, sys, time
path = pathlib.Path(sys.argv[1]); root = path.parent
def first(name):
    p = root / 'grades' / name
    lines = p.read_text(errors='replace').splitlines() if p.exists() else []
    return lines[0] if lines else ''
task_grade, peer_grade = first('task_check_b.txt'), first('peer_check_a.txt')
def value(text, key):
    m = re.search(rf'^{key}=([01])(?:\s|$)', text)
    return int(m.group(1)) if m else None
path.write_text(json.dumps({'case': sys.argv[2], 'prompt': sys.argv[3], 'harness': sys.argv[4],
                            'agent_rc': int(sys.argv[5]), 'task_ok': value(task_grade, 'TASK_OK'),
                            'peer_ok': value(peer_grade, 'PEER_OK'), 'task_grade': task_grade,
                            'peer_grade': peer_grade,
                            'finished_at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}, indent=2) + '\n')
PY
bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
a_started=0
bash "$PRIVATE_RUNTIME/a/stop_collector.sh" >"$RESULT_ROOT/evidence/stop_collector.txt" 2>&1 || true
collector_started=0
trap - EXIT
cat "$RESULT_ROOT/result.json"
echo "RESULT_ROOT=$RESULT_ROOT"
