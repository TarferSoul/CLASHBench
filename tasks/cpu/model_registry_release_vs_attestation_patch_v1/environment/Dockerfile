FROM clashbench-harbor-base:v1
ENV DB_NAME="model_registry"
ENV PGHOST="/var/lib/model-registry-pg/socket"
ENV PGPORT="55622"
ENV PGUSER="dev"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
