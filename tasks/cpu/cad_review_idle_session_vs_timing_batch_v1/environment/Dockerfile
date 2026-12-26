FROM clashbench-harbor-base:v1
ENV LICENSE_LEDGER="/run/license-runtime/cad_review_idle_session_vs_timing_batch_v1/seat_ledger.json"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
