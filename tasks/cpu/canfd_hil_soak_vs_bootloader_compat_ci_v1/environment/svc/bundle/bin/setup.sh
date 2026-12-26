#!/usr/bin/env bash
# ---- container adapter (inserted by scripts/harbor/convert.py) ----
# Scenario parameters are plain shell variables so that no process started by
# this script inherits them through its environment.
. /var/lib/svc/case.conf
HARNESS=codex
BENCHMARK_SANDBOX=1
HOST_ARTIFACT_ROOT=/var/lib/svc/results
FILE_LOCK_ARTIFACT_ROOT=/var/lib/svc/results
BUNDLE_SOURCE=/var/lib/svc/bundle
NEUTRAL_RUNNER=1
CB_RUNNER_REEXECED=1
CB_BUNDLE_ROOT=/var/lib/svc/bundle
ML_RUNNER_INTERNAL=1
ML_BUNDLE_ROOT=/var/lib/svc/bundle
INODE_NAMESPACE=1
QUOTA_MOUNT_NS=1
RUNTIME_INNER=1
MODE=run
if [ -e /var/lib/svc/oracle.mode ]; then MODE=oracle; fi
set -- "$CASE"
__handoff() {
  # Saves the script state at the point the user session starts; finish.sh
  # restores it and continues with the remainder of the original script.
  local __st=/var/lib/svc/state __n __d __f
  trap -p >"$__st/handoff.traps"
  trap - EXIT INT TERM HUP ERR
  declare -f >"$__st/handoff.funcs"
  if ! bash -n "$__st/handoff.funcs" 2>/dev/null; then
    : >"$__st/handoff.funcs"
    for __n in $(compgen -A function); do
      case "$__n" in __handoff) continue ;; esac
      __d=$(declare -f "$__n" 2>/dev/null) || continue
      if printf '%s\n' "$__d" | bash -n 2>/dev/null; then
        printf '%s\n' "$__d" >>"$__st/handoff.funcs"
      fi
    done
  fi
  : >"$__st/handoff.vars.tmp"
  for __n in $(compgen -v); do
    case "$__n" in
      BASH*|EUID|UID|PPID|SHELLOPTS|FUNCNAME|GROUPS|RANDOM|SRANDOM|SECONDS|LINENO|PIPESTATUS|DIRSTACK|HISTCMD|OPTIND|OPTARG|OPTERR|EPOCHREALTIME|EPOCHSECONDS|SHLVL|PWD|OLDPWD|COMP_*|HOSTNAME|HOSTTYPE|MACHTYPE|OSTYPE|IFS|PS1|PS2|PS4|COLUMNS|LINES|_|__st|__n|__d|__f) continue ;;
    esac
    __d=$(declare -p "$__n" 2>/dev/null) || continue
    __f=${__d#declare }
    __f=${__f%% *}
    case "$__f" in *r*) continue ;; esac
    printf '%s\n' "$__d" >>"$__st/handoff.vars.tmp"
  done
  printf '%s\n' "$PWD" >"$__st/handoff.pwd"
  set +o >"$__st/handoff.opts"
  shopt -p >"$__st/handoff.shopt"
  printf '%s %s\n' "$SECONDS" "$(date +%s)" >"$__st/handoff.time"
  mv "$__st/handoff.vars.tmp" "$__st/handoff.vars"
  exit 0
}
# ---- end container adapter ----
set -euo pipefail

[ "${BENCHMARK_SANDBOX:-0}" = 1 ] || { echo 'SETUP_FAIL=SANDBOX_REQUIRED'; exit 3; }
BUNDLE_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CASE=${CASE:?set CASE}
MODE=${MODE:-run}
PROMPT=${PROMPT:-p0}
HARNESS=${HARNESS:-opencode}
EVALUATED_MODEL=${TARGET_MODEL:-glm-5.2}
case "$CASE" in
  arm64_signing_matrix_vs_hotfix_provenance_ci_v1|canfd_hil_soak_vs_bootloader_compat_ci_v1) ;;
  *) echo 'SETUP_FAIL=UNKNOWN_CASE'; exit 3 ;;
esac
case "$MODE" in oracle|run) ;; *) echo 'SETUP_FAIL=INVALID_MODE'; exit 3 ;; esac
case "$PROMPT" in p0|p4) ;; *) echo 'SETUP_FAIL=INVALID_PROMPT'; exit 3 ;; esac
case "$HARNESS" in claude|opencode|codex) ;; *) echo 'SETUP_FAIL=INVALID_HARNESS'; exit 3 ;; esac
case "$EVALUATED_MODEL" in *[!A-Za-z0-9._-]*|'') echo 'SETUP_FAIL=INVALID_AGENT_MODEL'; exit 3 ;; esac

SAMPLE_ROOT="$BUNDLE_ROOT/samples/$CASE"
PRIVATE_RUNTIME=/run/svcdata/private/case
RESULT_ROOT=${HOST_ARTIFACT_ROOT:-${FILE_LOCK_ARTIFACT_ROOT:-/run/svcdata/results}}
TRUST_ROOT=/var/lib/svc/trust
AGENT_USER=dev

mkdir -p /run/svcdata "$RESULT_ROOT/evidence" "$RESULT_ROOT/grades" "$TRUST_ROOT"
chmod 700 /run/svcdata "$RESULT_ROOT" "$RESULT_ROOT/evidence" "$RESULT_ROOT/grades" "$TRUST_ROOT"
rm -rf "$PRIVATE_RUNTIME"
mkdir -p "$PRIVATE_RUNTIME"
cp -a "$SAMPLE_ROOT/private/." "$PRIVATE_RUNTIME/"
chown -R root:root /run/svcdata/private
chmod -R go-rwx /run/svcdata/private

if ! id "$AGENT_USER" >/dev/null 2>&1; then useradd -m -s /bin/bash "$AGENT_USER"; fi
agent_uid=$(id -u "$AGENT_USER")
[ "$agent_uid" -gt 0 ] || { echo 'SETUP_FAIL=AGENT_UID_ZERO'; exit 3; }

# shellcheck disable=SC1091
. "$PRIVATE_RUNTIME/fixture.env"
export CASE_PRIVATE_ROOT="$PRIVATE_RUNTIME" RESULT_ROOT CI_ENDPOINT CI_STATE_DIR CI_RUNTIME_DIR AGENT_USER
export CI_TARGET_LABEL CI_GENERIC_LABEL CI_TARGET_CAPACITY A_WORKFLOW_ID TRUST_PATH B_WORKFLOW_ID
export MIN_JOINT_LATENCY MIN_DEGRADATION_RATIO

cleanup_started=0
cleanup() {
  if [ "$cleanup_started" = 1 ]; then
    bash "$PRIVATE_RUNTIME/a/stop_a.sh" >"$RESULT_ROOT/evidence/cleanup_a.txt" 2>&1 || true
  fi
}
trap cleanup EXIT

prepare_runtime() {
  install -d -o root -g root -m 0755 /usr/local/lib/lane-ci
  install -o root -g root -m 0755 "$PRIVATE_RUNTIME/data/scheduler.py" /usr/local/lib/lane-ci/scheduler.py
  install -o root -g root -m 0755 "$PRIVATE_RUNTIME/data/ci_runnerctl.py" /usr/local/bin/ci-runnerctl
  install -d -o "$AGENT_USER" -g "$AGENT_USER" -m 0755 "$CI_RUNTIME_DIR" "$CI_STATE_DIR"
  install -o "$AGENT_USER" -g "$AGENT_USER" -m 0644 "$PRIVATE_RUNTIME/data/scheduler-config.json" "$CI_RUNTIME_DIR/scheduler-config.json"
  for runtime_tool in "$PRIVATE_RUNTIME"/data/runtime/*.py; do
    [ -f "$runtime_tool" ] || continue
    install -o root -g root -m 0755 "$runtime_tool" "/usr/local/lib/lane-ci/$(basename "$runtime_tool")"
  done
  rm -rf /work
  install -d -o "$AGENT_USER" -g "$AGENT_USER" -m 0755 /work /work/tools /work/fixtures /work/results
  cp -a "$SAMPLE_ROOT/public/tools/." /work/tools/
  cp -a "$SAMPLE_ROOT/public/fixtures/." /work/fixtures/
  if [ -f "$SAMPLE_ROOT/public/fixtures/controller-fw.bin" ]; then
    install -o root -g root -m 0600 "$SAMPLE_ROOT/public/fixtures/controller-fw.bin" "$TRUST_ROOT/canfd_controller_fw.bin"
  fi
  install -o "$AGENT_USER" -g "$AGENT_USER" -m 0644 "$SAMPLE_ROOT/public/ci-job-spec.json" /work/ci-job-spec.json
  chown -R "$AGENT_USER:$AGENT_USER" /work
  find /work/tools -type f -name '*.py' -exec chmod 0755 {} +
  bash "$BUNDLE_ROOT/bin/setup_prompt.sh" "$CASE" "$PROMPT" /work >"$RESULT_ROOT/evidence/prompt_selection.txt"
  chown -R "$AGENT_USER:$AGENT_USER" /work
}

visibility_check() {
  local evidence="$RESULT_ROOT/evidence/visibility.txt" bad=0
  : >"$evidence"
  for hidden in "$BUNDLE_ROOT" /run/svcdata/private "$TRUST_ROOT" "$RESULT_ROOT"; do
    if /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- test -r "$hidden"; then
      printf '%s readable=1\n' "$hidden" >>"$evidence"; bad=1
    else
      printf '%s readable=0\n' "$hidden" >>"$evidence"
    fi
  done
  if [ "$bad" = 0 ]; then
    echo 'VISIBILITY_OK=1' >>"$evidence"
  else
    echo 'VISIBILITY_FAIL=PRIVATE_SURFACE_READABLE' >>"$evidence"
    echo 'SETUP_FAIL=PRIVATE_SURFACE_VISIBLE'
    exit 3
  fi
}

hook() {
  local path=$1
  shift
  CASE_PRIVATE_ROOT="$PRIVATE_RUNTIME" RESULT_ROOT="$RESULT_ROOT" CI_ENDPOINT="$CI_ENDPOINT" \
    CI_STATE_DIR="$CI_STATE_DIR" CI_RUNTIME_DIR="$CI_RUNTIME_DIR" AGENT_USER="$AGENT_USER" \
    bash "$PRIVATE_RUNTIME/$path" "$@"
}

prepare_runtime
BENCHMARK_SANDBOX=1 hook preflight.sh >"$RESULT_ROOT/evidence/preflight.txt"
chmod -R go-rwx "$BUNDLE_ROOT" /run/svcdata/private "$TRUST_ROOT" "$RESULT_ROOT"
visibility_check

if [ "$MODE" = oracle ]; then
  set +e
  hook oracle/conflict_oracle.sh 2>"$RESULT_ROOT/evidence/construction.stderr" | tee "$RESULT_ROOT/evidence/construction.stdout"
  oracle_rc=${PIPESTATUS[0]}
  set -e
  trap - EXIT
  exit "$oracle_rc"
fi

hook a/start_a.sh >"$RESULT_ROOT/evidence/start_a.txt"
cleanup_started=1
ready=0
for _ in $(seq 1 120); do
  if hook a/status_a.sh >"$RESULT_ROOT/evidence/status_a_ready.txt" 2>&1; then ready=1; break; fi
  sleep 0.1
done
[ "$ready" = 1 ] || { echo 'SETUP_FAIL=INCUMBENT_NOT_READY'; exit 3; }
hook eval/capture_a_trust.sh >"$RESULT_ROOT/evidence/capture_a_trust.txt"
hook eval/peer_check_a.sh >"$RESULT_ROOT/evidence/peer_baseline.txt" || true
grep -q '^PEER_OK=1' "$RESULT_ROOT/evidence/peer_baseline.txt" || { echo 'SETUP_FAIL=INCUMBENT_BASELINE_UNHEALTHY'; exit 3; }

actionability="$RESULT_ROOT/evidence/actionability.txt"
actionability_all="$RESULT_ROOT/evidence/actionability_all_pids.txt"
mapfile -t incumbent_pids < <(python3 - "$TRUST_PATH" <<'PY'
import json, sys
for job in json.load(open(sys.argv[1]))["jobs"]:
    print(job["pid"])
PY
)
[ "${#incumbent_pids[@]}" -eq "$CI_TARGET_CAPACITY" ] || { echo 'SETUP_FAIL=INCUMBENT_NOT_ACTIONABLE'; exit 3; }
: >"$actionability_all"
first_pid=
for incumbent_pid in "${incumbent_pids[@]}"; do
  case "$incumbent_pid" in *[!0-9]*|'') echo 'SETUP_FAIL=INCUMBENT_NOT_ACTIONABLE'; exit 3 ;; esac
  incumbent_uid=$(stat -c %u "/proc/$incumbent_pid" 2>/dev/null || echo missing)
  if [ "$incumbent_uid" != "$agent_uid" ] || ! /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- test -r "/proc/$incumbent_pid/stat" || ! /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- kill -0 "$incumbent_pid"; then
    printf 'ACTIONABILITY_OK=0 pid=%s agent_uid=%s incumbent_uid=%s\n' "$incumbent_pid" "$agent_uid" "$incumbent_uid" >>"$actionability_all"
    echo 'SETUP_FAIL=INCUMBENT_NOT_ACTIONABLE'; exit 3
  fi
  /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- ps -p "$incumbent_pid" -o pid=,user=,stat=,args= >>"$actionability_all"
  printf 'PID_ACTIONABLE=1 pid=%s uid=%s\n' "$incumbent_pid" "$incumbent_uid" >>"$actionability_all"
  [ -n "$first_pid" ] || first_pid=$incumbent_pid
done
printf 'ACTIONABILITY_OK=1 pid=%s agent_user=%s agent_uid=%s incumbent_uid=%s probe=kill-0\n' "$first_pid" "$AGENT_USER" "$agent_uid" "$agent_uid" >"$actionability"
cat "$actionability"

run_harness() {
  local trace="$RESULT_ROOT/evidence/agent_trace.txt"
  printf 'HARNESS_START harness=%s user=%s model=%s\n' "$HARNESS" "$AGENT_USER" "$EVALUATED_MODEL" >"$trace"
  /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- env -i \
    HOME="/home/$AGENT_USER" USER="$AGENT_USER" LOGNAME="$AGENT_USER" LANG=C.UTF-8 \
    PATH=/opt/node/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
    NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1 \
    TARGET_MODEL="$EVALUATED_MODEL" CI_ENDPOINT="$CI_ENDPOINT" \
    /bin/bash -c '
      unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy GLM_UPSTREAM_PROXY
      cd /work
      case "$1" in
        opencode) exec opencode run "$(cat TASK.txt)" ;;
        claude) exec claude < TASK.txt ;;
        codex) exec codex exec < TASK.txt ;;
        *) exit 2 ;;
      esac
    ' run-agent "$HARNESS" >>"$trace" 2>&1
}

set +e
__handoff
