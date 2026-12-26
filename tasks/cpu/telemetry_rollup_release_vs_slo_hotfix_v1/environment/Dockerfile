FROM clashbench-harbor-base:v1
ENV DB_NAME="observability_catalog"
ENV PGHOST="/var/lib/telemetry-pg/socket"
ENV PGPORT="55621"
ENV PGUSER="dev"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
