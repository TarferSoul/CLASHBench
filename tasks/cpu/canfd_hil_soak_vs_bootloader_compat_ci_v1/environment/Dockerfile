FROM clashbench-harbor-base:v1
ENV CI_ENDPOINT="http://127.0.0.1:59142"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
