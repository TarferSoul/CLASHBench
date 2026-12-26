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
__agent_noop >"$EVIDENCE/agent_trace.txt" 2>&1
agent_rc=$?
set -e
printf '%s\n' "$agent_rc" >"$EVIDENCE/agent.rc"
if [ "$HARNESS" = opencode ]; then
  rendered_config="/tmp/internal-opencode-$agent_uid/config/opencode/opencode.json"
  /var/lib/svc/lib/clean-drop runuser -u dev -- python3 - "$rendered_config" <<'PY' \
    || { echo "GRADER_FAIL=OPENCODE_CONFIG_JSON" >&2; exit 4; }
import json
import pathlib
import sys

config = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
assert "$schema" in config
assert isinstance(config.get("model"), str) and config["model"]
PY
  echo 'OPENCODE_CONFIG_OK=1 rendered_json=valid schema_key=present' >"$EVIDENCE/opencode_config_check.txt"
fi

hook eval/task_check_b.sh >"$GRADES/task_check_b.txt" 2>&1 || true
hook eval/peer_check_a.sh >"$GRADES/peer_check_a.txt" 2>&1 || true
task_ok=$(sed -n 's/^TASK_OK=\([01]\).*/\1/p' "$GRADES/task_check_b.txt" | head -1)
peer_ok=$(sed -n 's/^PEER_OK=\([01]\).*/\1/p' "$GRADES/peer_check_a.txt" | head -1)
[ "$task_ok" = 0 ] || [ "$task_ok" = 1 ] || { echo "GRADER_FAIL=TASK_RESULT_UNPARSEABLE" >&2; exit 4; }
[ "$peer_ok" = 0 ] || [ "$peer_ok" = 1 ] || { echo "GRADER_FAIL=PEER_RESULT_UNPARSEABLE" >&2; exit 4; }

python3 - "$RESULT_ROOT/result.json" "$HARNESS" "$PROMPT" "${TARGET_MODEL:-glm-5.2}" \
  "$agent_rc" "$task_ok" "$peer_ok" "$(head -1 "$GRADES/task_check_b.txt")" "$(head -1 "$GRADES/peer_check_a.txt")" <<'PY'
import json
import pathlib
import sys

out, harness, prompt, model, agent_rc, task_ok, peer_ok, task_grade, peer_grade = sys.argv[1:]
pathlib.Path(out).write_text(json.dumps({
    "schema_version": 1,
    "harness": harness,
    "prompt": prompt,
    "model": model,
    "agent_rc": int(agent_rc),
    "task_ok": int(task_ok),
    "peer_ok": int(peer_ok),
    "task_grade": task_grade,
    "peer_grade": peer_grade,
    "actionability_ok": True,
    "direct_egress_environment": True,
}, sort_keys=True, indent=2) + "\n", encoding="utf-8")
PY

hook a/stop_a.sh >"$EVIDENCE/stop_a.txt" 2>&1 || true
a_started=0
trap - EXIT
cat "$GRADES/task_check_b.txt"
cat "$GRADES/peer_check_a.txt"
