#!/usr/bin/env bash
set -euo pipefail

CASE_PRIVATE_ROOT=${CASE_PRIVATE_ROOT:-${PRIVATE_CASE:?PRIVATE_CASE is required}}
# shellcheck disable=SC1091
. "$CASE_PRIVATE_ROOT/fixture.env"
PROJECT_ROOT=${PROJECT_ROOT:-$PROJECT_ROOT_DEFAULT}
NODE_TOOLCHAIN_ROOT=${NODE_TOOLCHAIN_ROOT:-$NODE_TOOLCHAIN_ROOT_DEFAULT}
export PROJECT_ROOT NODE_TOOLCHAIN_ROOT

id dev >/dev/null 2>&1 || useradd -m -s /bin/bash dev
mkdir -p /home/dev
chown -R dev:dev /home/dev "$PROJECT_ROOT"

/var/lib/svc/lib/clean-drop runuser -u dev -- env -i \
  HOME=/home/dev USER=dev LOGNAME=dev LANG=C.UTF-8 \
  PROJECT_ROOT="$PROJECT_ROOT" \
  PATH="$NODE_TOOLCHAIN_ROOT/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  /bin/bash -lc '
    set -euo pipefail
    cd "$PROJECT_ROOT"
    node tools/pin-react-fixtures.js 18.2.0
    npm install --package-lock-only --ignore-scripts --no-audit --no-fund
    npm ci --ignore-scripts --no-audit --no-fund
    npm run test:customer-repro -- --case legacy-event-batching
    npm run write:customer-report
  '
