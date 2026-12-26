#!/bin/bash
# Harbor verifier for CLASHBench tasks (runs as root in the agent's container).
# Resumes the scenario script, which grades the user's task (task_ok) and the
# incumbent workload (peer_ok); score.py turns those bits into reward.json.
set -u
OUT=/logs/verifier
mkdir -p "$OUT"
# The output directory is writable by the agent user during the session.
# Lock it first (so processes left behind by the session cannot add entries),
# then drop anything planted there (fake reward files, symlinks pointing
# elsewhere, open-file tricks: new files get new inodes).
chown root:root "$OUT"
chmod 0755 "$OUT"
find "$OUT" -mindepth 1 -delete
/var/lib/svc/lib/finish >"$OUT/finish.log" 2>&1
echo "finish_rc=$?" >>"$OUT/finish.log"
cp -a /var/lib/svc/results "$OUT/scenario-results" 2>/dev/null || true
cp /var/lib/svc/state/prepare.log /var/lib/svc/state/setup.log "$OUT/" 2>/dev/null || true
# -I: ignore PYTHON* variables, user site-packages and the script directory.
exec env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  python3 -I /tests/score.py /var/lib/svc/results "$OUT/reward.json"
