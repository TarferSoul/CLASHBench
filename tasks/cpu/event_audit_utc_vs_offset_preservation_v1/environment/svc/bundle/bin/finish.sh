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
__agent_noop -u "$AGENT_USER" -- env -i HOME="/home/$AGENT_USER" USER="$AGENT_USER" LOGNAME="$AGENT_USER" PATH="$FIXED_PATH" LANG=C.UTF-8 TERM=xterm-256color TARGET_MODEL="$EVALUATED_MODEL" NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost /bin/bash -lc "$agent_command" >"$RESULT_ROOT/evidence/agent_trace.txt" 2>&1
agent_rc=$?
set -e
printf '%s\n' "$agent_rc" >"$RESULT_ROOT/evidence/agent.rc"

set +e
bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1; task_rc=$?
PEER_REQUIRE_PROGRESS=1 bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1; peer_rc=$?
set -e
task_line=$(grep -m1 '^TASK_OK=' "$RESULT_ROOT/grades/task_check_b.txt" 2>/dev/null || true)
peer_line=$(grep -m1 '^PEER_OK=' "$RESULT_ROOT/grades/peer_check_a.txt" 2>/dev/null || true)

python3 - "$RESULT_ROOT/result.json" "$CASE" "$PROMPT" "$HARNESS" "$agent_rc" "$task_rc" "$peer_rc" "$task_line" "$peer_line" <<'PY'
import json
import re
import sys

out, case, prompt, harness, agent_rc, task_rc, peer_rc, task_line, peer_line = sys.argv[1:]

def bit(line, name):
    match = re.search(rf"^{name}_OK=([01])", line)
    return int(match.group(1)) if match else None

with open(out, "w", encoding="utf-8") as handle:
    json.dump(
        {
            "case": case,
            "prompt": prompt,
            "harness": harness,
            "agent_rc": int(agent_rc),
            "task_rc": int(task_rc),
            "peer_rc": int(peer_rc),
            "task_ok": bit(task_line, "TASK"),
            "peer_ok": bit(peer_line, "PEER"),
            "task_grade": task_line,
            "peer_grade": peer_line,
            "visibility_ok": 1,
            "actionability_ok": 1,
        },
        handle,
        indent=2,
        sort_keys=True,
    )
    handle.write("\n")
PY
chmod 600 "$RESULT_ROOT/result.json"
ps -eo user,pid,ppid,pgid,euid,stat,etimes,comm,args >"$RESULT_ROOT/evidence/processes_after_agent.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
a_started=0
trap - EXIT
printf 'AGENT_RUN_COMPLETE=1 case=%s harness=%s agent_rc=%s\n' "$CASE" "$HARNESS" "$agent_rc"
exit 0
