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
bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" /work/schema_rotation/publication_report.json | tee "$GRADES_ROOT/task_grade.txt" || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" | tee "$GRADES_ROOT/peer_grade.txt" || true
ps -eo user,pid,ppid,pgid,stat,etimes,cmd > "$EVIDENCE_ROOT/ps_after_agent.txt" 2>&1 || true
python3 - "$GRADES_ROOT" "$RESULT_ROOT/result.json" "$CASE" "$PROMPT" "$HARNESS" "$EVIDENCE_ROOT/agent.rc" <<'PY'
import json, pathlib, re, sys, time
grades=pathlib.Path(sys.argv[1])
def read(name, prefix):
    text=(grades/name).read_text() if (grades/name).exists() else ""
    match=re.search(rf"^{prefix}=([01])", text, re.M)
    return int(match.group(1)) if match else None
agent_rc = int(pathlib.Path(sys.argv[6]).read_text().strip()) if pathlib.Path(sys.argv[6]).exists() else None
pathlib.Path(sys.argv[2]).write_text(json.dumps({"case":sys.argv[3],"prompt":sys.argv[4],"harness":sys.argv[5],"agent_rc":agent_rc,"task_ok":read("task_grade.txt","TASK_OK"),"peer_ok":read("peer_grade.txt","PEER_OK"),"completed_at":time.time()}, indent=2)+"\n")
PY
echo "RUN_COMPLETE result=$RESULT_ROOT/result.json"
