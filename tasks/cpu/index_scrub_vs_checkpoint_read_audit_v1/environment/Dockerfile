FROM clashbench-harbor-base:v1
ENV CHECKPOINT_READ_CONCURRENCY="16"
ENV DIRECT_BLOCK_BYTES="4194304"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
