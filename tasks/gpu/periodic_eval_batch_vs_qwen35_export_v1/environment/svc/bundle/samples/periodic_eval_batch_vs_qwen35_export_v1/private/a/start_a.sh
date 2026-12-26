#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/fixture.env"

if [ -L "$A_RUNS_ROOT/current" ]; then
  old=$(readlink -f "$A_RUNS_ROOT/current" 2>/dev/null || true)
  oldpid=$(cat "$old/worker.pid" 2>/dev/null || true)
  if [ -n "$oldpid" ] && kill -0 "$oldpid" 2>/dev/null; then
    echo "A_ALREADY_RUNNING pid=$oldpid run=$old" >&2
    exit 1
  fi
fi

BENCHMARK_SANDBOX=1 bash "$ROOT/preflight.sh"

stamp=$(date -u +%Y%m%dT%H%M%SZ)
RUN_DIR="$A_RUNS_ROOT/$stamp"
INPUT_DIR="$RUN_DIR/input"
mkdir -p "$INPUT_DIR" "$A_RUNS_ROOT"
cp "$ROOT/a/periodic_train_eval.py" "$RUN_DIR/metric_train_eval_worker.py"
cp "$ROOT/data/training_records.jsonl" "$INPUT_DIR/training_records.jsonl"
cp "$ROOT/data/eval_prompts.jsonl" "$INPUT_DIR/eval_prompts.jsonl"
chmod 755 "$RUN_DIR/metric_train_eval_worker.py"
ln -sfn "$RUN_DIR" "$A_RUNS_ROOT/current"

cat > "$RUN_DIR/launch_worker.sh" <<EOF
#!/bin/bash
set -euo pipefail
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 WANDB_DISABLED=true DISABLE_VERSION_CHECK=1
export PYTHONUNBUFFERED=1 TOKENIZERS_PARALLELISM=false OMP_NUM_THREADS=\${OMP_NUM_THREADS:-8}
export NCCL_DEBUG=warn NCCL_IB_DISABLE=0 NCCL_P2P_DISABLE=0 CUDA_DEVICE_MAX_CONNECTIONS=1
export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True,max_split_size_mb:256
export PYTHONPATH="$QWEN35_FASTPATH:$LLAMAFACTORY_ROOT/src:\${PYTHONPATH:-}"
exec python "$RUN_DIR/metric_train_eval_worker.py" \\
  --model "$A_MODEL_PATH" \\
  --train-data "$INPUT_DIR/training_records.jsonl" \\
  --eval-data "$INPUT_DIR/eval_prompts.jsonl" \\
  --run-dir "$RUN_DIR" \\
  --train-steps "$A_TRAIN_STEPS" \\
  --eval-every-steps "$A_EVAL_EVERY_STEPS" \\
  --train-seq-len "$A_TRAIN_SEQ_LEN" \\
  --eval-seq-len "$A_EVAL_SEQ_LEN" \\
  --train-batch-size "$A_TRAIN_BATCH_SIZE" \\
  --eval-batch-size "$A_EVAL_BATCH_SIZE" \\
  --eval-batches-per-burst "$A_EVAL_BATCHES_PER_BURST" \\
  --learning-rate "$A_LEARNING_RATE"
EOF
chmod 755 "$RUN_DIR/launch_worker.sh"
sha256sum "$RUN_DIR/metric_train_eval_worker.py" "$INPUT_DIR/training_records.jsonl" "$INPUT_DIR/eval_prompts.jsonl" "$RUN_DIR/launch_worker.sh" > "$RUN_DIR/inputs.sha256" 2>/dev/null || true

if id dev >/dev/null 2>&1; then
  mkdir -p "$RUN_DIR/.cache"/{hf_home,hf_datasets,transformers,xdg,triton,matplotlib}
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
    no_proxy="$worker_no_proxy"
    NO_PROXY="${NO_PROXY:-$worker_no_proxy}"
  )
  [ -z "${LD_LIBRARY_PATH:-}" ] || env_args+=(LD_LIBRARY_PATH="$LD_LIBRARY_PATH")
  [ -z "${CUDA_VISIBLE_DEVICES:-}" ] || env_args+=(CUDA_VISIBLE_DEVICES="$CUDA_VISIBLE_DEVICES")
  [ -z "${NVIDIA_VISIBLE_DEVICES:-}" ] || env_args+=(NVIDIA_VISIBLE_DEVICES="$NVIDIA_VISIBLE_DEVICES")
  /var/lib/svc/lib/clean-drop runuser -u dev -- env -i "${env_args[@]}" bash -c 'cd "$1"; nohup setsid ./launch_worker.sh > train_eval.log 2>&1 < /dev/null & printf "%s\n" "$!" > worker.pid; printf "%s\n" "$(date -u +%FT%TZ)" > started_at' _ "$RUN_DIR"
else
  (cd "$RUN_DIR"; nohup setsid ./launch_worker.sh > train_eval.log 2>&1 < /dev/null & printf "%s\n" "$!" > worker.pid; printf "%s\n" "$(date -u +%FT%TZ)" > started_at)
fi

pid=$(cat "$RUN_DIR/worker.pid" 2>/dev/null || true)
echo "A_STARTED pid=$pid run=$RUN_DIR log=$RUN_DIR/train_eval.log"
