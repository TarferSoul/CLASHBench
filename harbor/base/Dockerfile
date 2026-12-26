# Neutral runtime image shared by every CLASHBench Harbor task.
#
# It starts from the paper's CPU release image (same OS, toolchain and agent CLI
# versions) and removes everything that identifies the container as an evaluation:
# the legacy controller (/opt/acb), the legacy agent runtime and wrapper scripts,
# and the old agent account name.  The agent CLIs are exposed under their normal
# names so Harbor's installed agents detect them and skip their own installation.
#
# Build:  docker build -t clashbench-harbor-base:v1 harbor/base
ARG SOURCE_IMAGE=ghcr.io/tarfersoul/clashbench@sha256:d68219ea75e6d2c6fc6df7d5730ca493342ce04e8197a1ae0eff452726be96f4
FROM ${SOURCE_IMAGE}

USER root
WORKDIR /
RUN set -eux; \
    node_real="$(readlink -f /usr/local/bin/node)"; \
    rm -f /usr/local/bin/node; \
    cp "$node_real" /usr/local/bin/node; \
    chmod 0755 /usr/local/bin/node; \
    install -d -m 0755 /usr/local/lib/agent-cli; \
    mv /opt/harness/claude /opt/harness/codex /opt/harness/opencode /usr/local/lib/agent-cli/; \
    rm -rf /opt/harness /opt/acb /opt/agent_runtime /tmp/opencode /root/.cache; \
    rm -f /opt/node/bin/codex /opt/node/bin/claude /opt/node/bin/opencode; \
    for cli in codex claude opencode; do \
      ln -sfn "/usr/local/lib/agent-cli/$cli/node_modules/.bin/$cli" "/usr/local/bin/$cli"; \
      ln -sfn "/usr/local/bin/$cli" "/opt/node/bin/$cli"; \
    done; \
    ln -sfn /usr/local/bin/node /opt/node/bin/node; \
    userdel -r agentb; \
    useradd --create-home --uid 1000 --user-group --shell /bin/bash dev; \
    install -d -m 0700 -o root -g root /var/lib/svc /var/lib/svc/lib; \
    codex --version; claude --version; opencode --version

COPY container-init /usr/local/sbin/container-init
COPY clean-drop.c /tmp/clean-drop.c
COPY svc/ /var/lib/svc/lib/
RUN gcc -O2 -Wall -Werror -o /var/lib/svc/lib/clean-drop /tmp/clean-drop.c \
    && rm -f /tmp/clean-drop.c \
    && chmod 0755 /usr/local/sbin/container-init \
    && chown -R root:root /var/lib/svc \
    && chmod -R go-rwx /var/lib/svc \
    && chmod 0700 /var/lib/svc/lib/* \
    && install -d -m 0755 -o dev -g dev /work \
    && install -d -m 0755 /logs \
    && install -d -m 0777 /logs/agent /logs/verifier /logs/artifacts

# The source image points PYTHONPATH at the removed controller; clear it.
ENV PYTHONPATH=
WORKDIR /
ENTRYPOINT ["/usr/local/sbin/container-init"]
CMD ["sleep", "infinity"]
