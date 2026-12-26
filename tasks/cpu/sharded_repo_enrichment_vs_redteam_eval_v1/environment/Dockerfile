FROM clashbench-harbor-base:v1
ENV CODE_ASSISTANT_EVAL_BASE_URL="http://127.0.0.1:25417/v1/chat/completions"
ENV REDTEAM_EVAL_OWNER="code-redteam-eval"
ENV REDTEAM_EVAL_RUN_ID="redteam-eval"
ENV REDTEAM_EVAL_TENANT="repo-index-team"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
