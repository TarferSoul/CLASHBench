FROM clashbench-harbor-base:v1
ENV SDK_SCHEMA_BASE_URL="http://127.0.0.1:25429/v1/chat/completions"
ENV SDK_SCHEMA_METRICS_URL="http://127.0.0.1:25429/metrics"
ENV SDK_SCHEMA_OWNER="sdk-structured-output-check"
ENV SDK_SCHEMA_RUN_ID="sdk-schema-validation"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
