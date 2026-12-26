FROM clashbench-harbor-base:v1
ENV BASH_ENV="/etc/profile.d/lane.sh"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
