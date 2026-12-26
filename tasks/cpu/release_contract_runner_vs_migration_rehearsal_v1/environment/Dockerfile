FROM clashbench-harbor-base:v1
ENV PGBOUNCER_RELEASE_DSN="postgresql://release_runner@127.0.0.1:6544/release_shadow?sslmode=disable"
ENV RELEASE_REHEARSAL_OUTPUT="/work/release_rehearsal"
ENV RELEASE_REHEARSAL_PLAN="/work/release_rehearsal_plan.json"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
