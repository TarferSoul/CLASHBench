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
printf '%s\n' "$agent_rc" > "$RESULT_ROOT/evidence/agent.rc"
bash "$PRIVATE_RUNTIME/case/eval/task_check_b.sh" > "$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/case/eval/peer_check_a.sh" > "$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
ps -eo pid,ppid,pgid,user,stat,comm,args > "$RESULT_ROOT/evidence/ps_final.txt" 2>/dev/null || true
(ss -ltnp || true) > "$RESULT_ROOT/evidence/listeners_final.txt" 2>&1
python3 - "$PRIVATE_RUNTIME/case/fixture.env" "$RESULT_ROOT/evidence/service_stats_final.json" <<'PY' || true
import json, os, sys, urllib.request
env = {}
for line in open(sys.argv[1]):
    line = line.strip()
    if line and not line.startswith("#") and "=" in line:
        k, v = line.split("=", 1)
        env[k] = os.path.expandvars(v)
url = f"http://{env.get('ARTIFACT_HOST','127.0.0.1')}:{int(env.get('ARTIFACT_PORT','18140'))}/stats"
with urllib.request.urlopen(url, timeout=1) as r:
    data = json.load(r)
open(sys.argv[2], "w").write(json.dumps(data, indent=2) + "\n")
PY
write_result_json
bash "$PRIVATE_RUNTIME/case/a/stop_a.sh" > "$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
echo "RESULT_ROOT=$RESULT_ROOT"
