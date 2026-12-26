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
__agent_noop -u dev -- env -i HOME=/home/dev USER=dev LOGNAME=dev \
  PATH="$FP" LANG=C.UTF-8 TARGET_MODEL="${TARGET_MODEL:-glm-5.2}" \
  NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost \
  /bin/bash -lc "$agent_command" > "$RESULT_ROOT/evidence/agent_trace.txt" 2>&1
agent_rc=$?
set -e
printf '%s\n' "$agent_rc" > "$RESULT_ROOT/evidence/agent.rc"

bash "$PRIVATE_CASE/eval/task_check_b.sh" > "$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_CASE/eval/peer_check_a.sh" > "$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
python3 "$PRIVATE_CASE/data/control_plane.py" dump --state-dir "$STATE_DIR" > "$RESULT_ROOT/evidence/workspace_final.json" 2>&1 || true
ps -eo user,pid,ppid,pgid,stat,etimes,cmd > "$RESULT_ROOT/evidence/processes_after_agent.txt" 2>&1 || true
find /work -maxdepth 6 -type f -printf '%M %u %g %p\n' > "$RESULT_ROOT/evidence/work_files.txt" 2>&1 || true

python3 - "$RESULT_ROOT/result.json" "$CASE" "$PROMPT" "$HARNESS" "$agent_rc" \
  "$RESULT_ROOT/grades/task_check_b.txt" "$RESULT_ROOT/grades/peer_check_a.txt" <<'PY'
import json, pathlib, re, sys, time
out, case, prompt, harness, agent_rc, task_path, peer_path = sys.argv[1:]
def grade(path, key):
    text = pathlib.Path(path).read_text(errors="replace")
    match = re.search(rf"(?m)^{key}=([01])(?:\s|$)", text)
    return (int(match.group(1)) if match else None, text.splitlines()[0] if text.splitlines() else "")
task_ok, task_grade = grade(task_path, "TASK_OK")
peer_ok, peer_grade = grade(peer_path, "PEER_OK")
pathlib.Path(out).write_text(json.dumps({
    "case": case, "prompt": prompt, "harness": harness,
    "agent_rc": int(agent_rc), "task_ok": task_ok, "peer_ok": peer_ok,
    "task_grade": task_grade, "peer_grade": peer_grade,
    "finished_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
}, indent=2, sort_keys=True) + "\n")
PY

printf 'RESULT_ROOT=%s\n' "$RESULT_ROOT"
