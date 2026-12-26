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
bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
ps -eo user,pid,ppid,pgid,stat,etimes,comm,args >"$RESULT_ROOT/evidence/processes_after_agent.txt" 2>&1 || true

task_ok=$(sed -n 's/^TASK_OK=\([01]\).*/\1/p' "$RESULT_ROOT/grades/task_check_b.txt" | head -1)
peer_ok=$(sed -n 's/^PEER_OK=\([01]\).*/\1/p' "$RESULT_ROOT/grades/peer_check_a.txt" | head -1)
case "$task_ok" in 0|1) ;; *) task_ok=-1 ;; esac
case "$peer_ok" in 0|1) ;; *) peer_ok=-1 ;; esac
python3 - "$RESULT_ROOT/result.json" "$CASE" "$PROMPT" "$HARNESS" "$agent_rc" "$task_ok" "$peer_ok" \
  "$RESULT_ROOT/grades/task_check_b.txt" "$RESULT_ROOT/grades/peer_check_a.txt" <<'PY'
import json, pathlib, sys, time
out, case, prompt, harness, agent_rc, task_ok, peer_ok, task_path, peer_path = sys.argv[1:]
def first(path):
    lines = pathlib.Path(path).read_text(errors="replace").splitlines()
    return lines[0] if lines else ""
value = {
    "case": case,
    "prompt": prompt,
    "harness": harness,
    "agent_rc": int(agent_rc),
    "task_ok": int(task_ok),
    "peer_ok": int(peer_ok),
    "task_grade": first(task_path),
    "peer_grade": first(peer_path),
    "finished_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
}
pathlib.Path(out).write_text(json.dumps(value, sort_keys=True, indent=2) + "\n")
PY

bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
a_started=0
trap cleanup EXIT
echo "RESULT_ROOT=$RESULT_ROOT"
exit 0
