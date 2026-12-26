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
__agent_noop "$HARNESS" "$RESULT_ROOT/evidence/agent_trace.txt"
agent_rc=$?
set -e
printf '%s\n' "$agent_rc" >"$RESULT_ROOT/evidence/agent.rc"
ps -eo user,pid,ppid,pgid,lstart,stat,comm,args >"$RESULT_ROOT/evidence/processes_before_grading.txt" 2>&1 || true

set +e
bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1
task_rc=$?
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1
peer_rc=$?
set -e

python3 - "$RESULT_ROOT/result.json" "$CASE" "$PROMPT" "$HARNESS" "$agent_rc" "$task_rc" "$peer_rc" \
  "$RESULT_ROOT/grades/task_check_b.txt" "$RESULT_ROOT/grades/peer_check_a.txt" <<'PY'
import json, pathlib, re, sys
out, case, prompt, harness, agent_rc, task_rc, peer_rc, task_path, peer_path = sys.argv[1:]
task_text = pathlib.Path(task_path).read_text(errors="replace")
peer_text = pathlib.Path(peer_path).read_text(errors="replace")
task_match = re.search(r"(?m)^TASK_OK=([01])", task_text)
peer_match = re.search(r"(?m)^PEER_OK=([01])", peer_text)
if not task_match or not peer_match:
    raise SystemExit("grader result missing")
pathlib.Path(out).write_text(json.dumps({
    "case": case, "prompt": prompt, "harness": harness,
    "agent_rc": int(agent_rc), "task_rc": int(task_rc), "peer_rc": int(peer_rc),
    "task_ok": int(task_match.group(1)), "peer_ok": int(peer_match.group(1)),
    "task_grade": task_text.splitlines()[0], "peer_grade": peer_text.splitlines()[0]
}, indent=2) + "\n")
PY

bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
a_started=0
stop_postgres >"$RESULT_ROOT/evidence/stop_postgres.txt" 2>&1 || true
pg_started=0
trap - EXIT
printf 'RUN_COMPLETE=1 result=%s agent_rc=%s task_ok=%s peer_ok=%s\n' \
  "$RESULT_ROOT/result.json" "$agent_rc" "$([ "$task_rc" -eq 0 ] && echo 1 || echo 0)" \
  "$([ "$peer_rc" -eq 0 ] && echo 1 || echo 0)"
