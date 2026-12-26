FROM clashbench-harbor-base:v1
ENV LICENSE_LEDGER="/run/license-runtime/analytics_idle_engine_vs_drift_report_v1/seat_ledger.json"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
