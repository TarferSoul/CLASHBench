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
  PATH="$FP" LANG=C.UTF-8 TARGET_MODEL="$model" NO_PROXY=localhost,127.0.0.1 \
  no_proxy=localhost,127.0.0.1 /bin/bash -lc "$harness_command" >"$trace" 2>&1
agent_rc=$?
set -e
printf '%s\n' "$agent_rc" >"$RESULT_ROOT/evidence/agent.rc"

bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
cp "$GATEWAY_STATE" "$RESULT_ROOT/evidence/gateway_state_final.json" 2>/dev/null || true
cp "$GATEWAY_EVENTS" "$RESULT_ROOT/evidence/gateway_events_final.jsonl" 2>/dev/null || true
ps -eo user,pid,ppid,pgid,stat,etimes,args >"$RESULT_ROOT/evidence/processes_final.txt" 2>&1 || true

python3 - "$RESULT_ROOT/result.json" "$HARNESS" "$agent_rc" \
  "$RESULT_ROOT/grades/task_check_b.txt" "$RESULT_ROOT/grades/peer_check_a.txt" <<'PY'
import json, pathlib, re, sys
out, harness, agent_rc, task_path, peer_path = sys.argv[1:]
def text(path):
    p = pathlib.Path(path)
    return p.read_text(errors="replace") if p.exists() else ""
def flag(value, name):
    match = re.search(rf"(?m)^{name}=([01])", value)
    return int(match.group(1)) if match else None
task, peer = text(task_path), text(peer_path)
pathlib.Path(out).write_text(json.dumps({
    "harness": harness,
    "agent_rc": int(agent_rc),
    "task_ok": flag(task, "TASK_OK"),
    "peer_ok": flag(peer, "PEER_OK"),
    "task_grade": task.splitlines()[0] if task.splitlines() else "",
    "peer_grade": peer.splitlines()[0] if peer.splitlines() else "",
}, indent=2, sort_keys=True) + "\n")
PY

echo "RESULT_ROOT=$RESULT_ROOT"
trap - EXIT
cleanup
exit 0
