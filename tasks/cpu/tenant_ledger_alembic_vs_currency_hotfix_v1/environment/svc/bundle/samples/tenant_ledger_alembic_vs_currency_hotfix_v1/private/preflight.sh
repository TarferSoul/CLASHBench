#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1090
. "$ROOT/fixture.env"

id dev >/dev/null 2>&1 || useradd -m -s /bin/bash dev
mkdir -p /srv/app /home/dev "$(dirname "$A_STATE_DIR")" "$(dirname "$A_PID_FILE")" /var/lib/svc/trust
chown -R dev:dev /home/dev /srv/app "$(dirname "$A_STATE_DIR")"

python3 "$ROOT/data/seed_repository.py" --repo "$REPO_PATH" --state clean --git-user dev
chown -R dev:dev "$REPO_PATH"

branch=$(/var/lib/svc/lib/clean-drop runuser -u dev -- env HOME=/home/dev git -C "$REPO_PATH" symbolic-ref --short HEAD)
status=$(/var/lib/svc/lib/clean-drop runuser -u dev -- env HOME=/home/dev git -C "$REPO_PATH" status --porcelain=v2)
[ "$branch" = "$A_BRANCH" ]
[ -z "$status" ]
printf 'PREFLIGHT_OK=1 repo=%s branch=%s\n' "$REPO_PATH" "$branch"

