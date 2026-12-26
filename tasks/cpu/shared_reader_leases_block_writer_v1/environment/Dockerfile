FROM clashbench-harbor-base:v1
ENV REDIS_HOST="127.0.0.1"
ENV REDIS_PORT="6389"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
