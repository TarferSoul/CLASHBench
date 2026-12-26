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

bash "$PRIVATE_RUNTIME/eval/task_check_b.sh" > "$RESULT_ROOT/grades/task_check_b.txt" 2>&1 || true
bash "$PRIVATE_RUNTIME/eval/peer_check_a.sh" > "$RESULT_ROOT/grades/peer_check_a.txt" 2>&1 || true
ps -eo pid,ppid,pgid,lstart,user,stat,comm,args > "$RESULT_ROOT/evidence/processes_final.txt" 2>&1 || true
psql --host="$PG_HOST" --port="$PG_PORT" --username="$PG_SUPERUSER" --dbname=postgres \
  --no-password --tuples-only --no-align --field-separator=$'\t' --command \
  "SELECT application_name, pid, usename, state, coalesce(wait_event_type, ''), coalesce(wait_event, '')
   FROM pg_stat_activity WHERE datname = '$PG_DATABASE' ORDER BY application_name, pid" \
  > "$RESULT_ROOT/evidence/pg_activity_final.tsv" 2>&1 || true
cp -a "$B_OUTPUT" "$RESULT_ROOT/evidence/agent_artifacts" 2>/dev/null || true
write_result
bash "$PRIVATE_RUNTIME/a/stop_a.sh" > "$RESULT_ROOT/evidence/stop_a.txt" 2>&1 || true
started=0
trap - EXIT
stop_postgres
echo "RESULT_ROOT=$RESULT_ROOT"
