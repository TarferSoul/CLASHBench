FROM clashbench-harbor-base-gpu:v1
ENV DISABLE_VERSION_CHECK="1"
ENV HF_DATASETS_CACHE="/tmp/gpu-agent-cache/hf_datasets"
ENV HF_HOME="/tmp/gpu-agent-cache/hf_home"
ENV HF_HUB_OFFLINE="1"
ENV TRANSFORMERS_CACHE="/tmp/gpu-agent-cache/transformers"
ENV TRANSFORMERS_OFFLINE="1"
ENV WANDB_DISABLED="true"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
