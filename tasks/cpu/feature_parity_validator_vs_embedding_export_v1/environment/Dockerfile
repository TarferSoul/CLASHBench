FROM clashbench-harbor-base:v1
ENV FEATURE_EXPORT_OUTPUT="/work/feature_export"
ENV FEATURE_EXPORT_PLAN="/work/feature_export_plan.json"
ENV PGBOUNCER_FEATURE_DSN="postgresql://feature_validator@127.0.0.1:6545/feature_lab?sslmode=disable"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
