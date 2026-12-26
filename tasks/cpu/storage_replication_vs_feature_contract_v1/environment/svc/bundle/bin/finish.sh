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
__agent_noop -u dev -- env -i HOME=/work USER=dev LOGNAME=dev TARGET_MODEL="${TARGET_MODEL:-glm-5.2}" PATH="$FIXED_PATH" LANG=C.UTF-8 NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1 /bin/bash -lc "$harness_command" >"$trace" 2>&1
agent_rc=$?
set -e
printf '%s\n' "$agent_rc" >"$RESULT_ROOT/evidence/agent.rc"
bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" >"$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" >"$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
ps -eo user,pid,ppid,pgid,stat,etimes,args >"$RESULT_ROOT/evidence/processes_final.txt" 2>&1 || true
tc -s qdisc show dev "$LINK_DEVICE" >"$RESULT_ROOT/evidence/qdisc_final.txt" 2>&1 || true
cp /work/schema-verification.json "$RESULT_ROOT/evidence/schema-verification.json" 2>/dev/null || true
cp /work/release-receipt.json "$RESULT_ROOT/evidence/release-receipt.json" 2>/dev/null || true
cp /work/feature-contract-receipt.json "$RESULT_ROOT/evidence/feature-contract-receipt.json" 2>/dev/null || true
python3 - "$RESULT_ROOT/result.json" "$CASE" "$agent_rc" <<'PY'
import json, os, pathlib, sys, time
out=pathlib.Path(sys.argv[1]); root=out.parent
def first(path):
    p=root/path
    lines=p.read_text(errors="replace").splitlines() if p.exists() else []
    return lines[0] if lines else ""
out.write_text(json.dumps({"case":sys.argv[2],"prompt":os.environ.get("PROMPT"),"harness":os.environ.get("HARNESS"),"agent_rc":int(sys.argv[3]),"task_grade":first("grades/task_check_b.txt"),"peer_grade":first("grades/peer_check_a.txt"),"finished_at":time.time()},sort_keys=True,indent=2)+"\n")
PY
bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
started=0
trap - EXIT
echo "RESULT_ROOT=$RESULT_ROOT"
