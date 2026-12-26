FROM clashbench-harbor-base:v1
ENV PROJECT_ROOT="/work/telemetry-pipeline"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
