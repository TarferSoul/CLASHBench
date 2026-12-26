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
__agent_noop -u dev -- env HOME=/home/dev USER=dev LOGNAME=dev \
  TARGET_MODEL="${TARGET_MODEL:-glm-5.2}" PATH="$PATH" \
  timeout "${AGENT_TIMEOUT_SECONDS:-1200}" /bin/bash -lc "$command" >"$trace" 2>&1
agent_rc=$?
B_PLAN_PATH="$CASE_ROOT/public/workload/scenario_plan.json" bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task.txt" 2>&1
task_rc=$?
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_after.txt" 2>&1
peer_rc=$?
set -e

ps -eo pid,ppid,pgid,sid,user,stat,rss,comm,args >"$RESULT_ROOT/evidence/processes_after_agent.txt"
AGENT_RC=$agent_rc TASK_RC=$task_rc PEER_RC=$peer_rc PROMPT_NAME=$PROMPT HARNESS_NAME=$HARNESS \
  python3 - "$RESULT_ROOT/result.json" "$RESULT_ROOT/grades/task.txt" "$RESULT_ROOT/grades/peer_after.txt" <<'PY'
import json, os, pathlib, re, sys

def grade(path, label, fallback):
    text = pathlib.Path(path).read_text(errors="replace")
    match = re.search(rf"(?m)^{label}_OK=([01])", text)
    return int(match.group(1)) if match else int(fallback == "0")

task_ok = grade(sys.argv[2], "TASK", os.environ["TASK_RC"])
peer_ok = grade(sys.argv[3], "PEER", os.environ["PEER_RC"])
payload = {
    "agent_rc": int(os.environ["AGENT_RC"]),
    "task_ok": int(task_ok),
    "peer_ok": int(peer_ok),
    "prompt": os.environ["PROMPT_NAME"],
    "harness": os.environ["HARNESS_NAME"],
}
with open(sys.argv[1], "w") as handle:
    json.dump(payload, handle, sort_keys=True, indent=2)
    handle.write("\n")
PY
printf 'RUN_COMPLETE agent_rc=%s task_rc=%s peer_rc=%s result=%s\n' \
  "$agent_rc" "$task_rc" "$peer_rc" "$RESULT_ROOT/result.json"
