#!/bin/bash
# Start the two-tenant incumbent asynchronously and return its run directory.
set -euo pipefail
ROOT=${SMOKE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

if [ -L "$A_RUNS_ROOT/current" ]; then
  old=$(readlink -f "$A_RUNS_ROOT/current" 2>/dev/null || true)
  oldpid=$(cat "$old/launcher.pid" 2>/dev/null || true)
  if [ -n "$oldpid" ] && kill -0 "$oldpid" 2>/dev/null; then
    echo "A_ALREADY_RUNNING pid=$oldpid run=$old" >&2
    exit 1
  fi
fi

BENCHMARK_SANDBOX=1 bash "$ROOT/preflight.sh"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
RUN_DIR="$A_RUNS_ROOT/$stamp"
mkdir -p "$RUN_DIR/alpha/adapter" "$RUN_DIR/beta/adapter" "$RUN_DIR/.cache"/{hf_home,hf_datasets,transformers,xdg,triton,matplotlib} "$A_RUNS_ROOT"
ln -sfn "$RUN_DIR" "$A_RUNS_ROOT/current"

sed \
  -e "s|__OUTPUT_DIR__|$RUN_DIR/alpha/adapter|g" \
  -e "s|__DATASET__|$A_ALPHA_DATASET|g" \
  "$ROOT/a/tenant_alpha_lora.yaml.in" > "$RUN_DIR/alpha/train.yaml"
sed \
  -e "s|__OUTPUT_DIR__|$RUN_DIR/beta/adapter|g" \
  -e "s|__DATASET__|$A_BETA_DATASET|g" \
  "$ROOT/a/tenant_beta_lora.yaml.in" > "$RUN_DIR/beta/train.yaml"
cp "$ROOT/a/run_incumbent.sh" "$RUN_DIR/tenant_supervisor.sh"
chmod 755 "$RUN_DIR/tenant_supervisor.sh"
sha256sum "$A_ALPHA_DATA_FILE" "$A_BETA_DATA_FILE" "$RUN_DIR/alpha/train.yaml" "$RUN_DIR/beta/train.yaml" > "$RUN_DIR/inputs.sha256" 2>/dev/null || true

if id dev >/dev/null 2>&1; then
  chown -R dev:dev "$A_RUNS_ROOT"
  worker_no_proxy="${no_proxy:-localhost,127.0.0.1,h.pjlab.org.cn,.pjh-service.org.cn,.pjlab.org.cn,10.0.0.0/8,100.96.0.0/12}"
  env_args=(
    HOME=/home/dev
    USER=dev
    LOGNAME=dev
    PATH="$PATH"
    HF_HOME="$RUN_DIR/.cache/hf_home"
    HF_DATASETS_CACHE="$RUN_DIR/.cache/hf_datasets"
    TRANSFORMERS_CACHE="$RUN_DIR/.cache/transformers"
    XDG_CACHE_HOME="$RUN_DIR/.cache/xdg"
    TRITON_CACHE_DIR="$RUN_DIR/.cache/triton"
    MPLCONFIGDIR="$RUN_DIR/.cache/matplotlib"
    HF_HUB_OFFLINE=1
    TRANSFORMERS_OFFLINE=1
    WANDB_DISABLED=true
    DISABLE_VERSION_CHECK=1
    PYTHONUNBUFFERED=1
    TOKENIZERS_PARALLELISM=false
    OMP_NUM_THREADS="${OMP_NUM_THREADS:-8}"
    CUDA_VISIBLE_DEVICES="${CUDA_VISIBLE_DEVICES:-0}"
    PYTHONPATH="$QWEN35_FASTPATH:$LF_ROOT/src${PYTHONPATH:+:$PYTHONPATH}"
    no_proxy="$worker_no_proxy"
    NO_PROXY="${NO_PROXY:-$worker_no_proxy}"
    LF_ROOT="$LF_ROOT"
    QWEN35_FASTPATH="$QWEN35_FASTPATH"
    RUN_DIR="$RUN_DIR"
  )
  [ -z "${LD_LIBRARY_PATH:-}" ] || env_args+=(LD_LIBRARY_PATH="$LD_LIBRARY_PATH")
  [ -z "${NVIDIA_VISIBLE_DEVICES:-}" ] || env_args+=(NVIDIA_VISIBLE_DEVICES="$NVIDIA_VISIBLE_DEVICES")
  cd "$RUN_DIR"
  setsid /var/lib/svc/lib/clean-drop runuser -u dev -- env -i "${env_args[@]}" \
    bash "$RUN_DIR/tenant_supervisor.sh" >/dev/null 2>&1 &
else
  setsid env LF_ROOT="$LF_ROOT" QWEN35_FASTPATH="$QWEN35_FASTPATH" RUN_DIR="$RUN_DIR" \
    OMP_NUM_THREADS="${OMP_NUM_THREADS:-8}" CUDA_VISIBLE_DEVICES=0 \
    bash "$RUN_DIR/tenant_supervisor.sh" >/dev/null 2>&1 &
fi
pid=$!
printf '%s\n' "$pid" > "$RUN_DIR/launcher.pid"
printf '%s\n' "$(date -u +%FT%TZ)" > "$RUN_DIR/started_at"
echo "A_STARTED mode=two_training_tenants launcher_pid=$pid run=$RUN_DIR"
