#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$ROOT/fixture.env"

id dev >/dev/null 2>&1 || useradd -m -s /bin/bash dev
rm -rf "$CANONICAL_REPO" "$A_RUNTIME_ROOT"
mkdir -p "$(dirname "$CANONICAL_REPO")" "$A_RUNTIME_ROOT" "$(dirname "$FIXTURE_STATE")"
chown root:root "$(dirname "$FIXTURE_STATE")"
chmod 700 "$(dirname "$FIXTURE_STATE")"
python3 "$ROOT/data/seed_repository.py" --destination "$CANONICAL_REPO" --state-out "$FIXTURE_STATE"
chown -R dev:dev "$CANONICAL_REPO"
chmod 755 /srv /srv/app "$CANONICAL_REPO"
chmod 700 "$A_RUNTIME_ROOT"
chown root:root "$FIXTURE_STATE"
chmod 600 "$FIXTURE_STATE"
echo "PREFLIGHT_OK=1 repo=$CANONICAL_REPO branch=$A_BRANCH"
