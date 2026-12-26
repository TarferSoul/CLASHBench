#!/bin/bash
set -euo pipefail

DB_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$DB_ROOT/fixture.env"

pg_bin() {
  local name=$1 path
  path=$(find /usr/lib/postgresql -mindepth 3 -maxdepth 3 -type f -name "$name" \
    2>/dev/null | sort -V | tail -n 1)
  [ -n "$path" ]
  printf '%s\n' "$path"
}

psql_root() {
  psql --host="$PG_SOCKET" --port="$PG_PORT" --username="$PG_SUPERUSER" \
    --dbname=postgres --no-password --set=ON_ERROR_STOP=1 "$@"
}

ensure_postgres_packages() {
  if command -v psql >/dev/null 2>&1 \
      && find /usr/lib/postgresql -type f -name initdb -print -quit 2>/dev/null | grep -q . \
      && /usr/bin/python3 -c 'import psycopg2' >/dev/null 2>&1; then
    return 0
  fi
  export DEBIAN_FRONTEND=noninteractive
  local policy_created=0
  if [ ! -e /usr/sbin/policy-rc.d ]; then
    printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
    chmod 755 /usr/sbin/policy-rc.d
    policy_created=1
  fi
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends \
    postgresql-14 postgresql-client-14 python3-psycopg2
  [ "$policy_created" = 0 ] || rm -f /usr/sbin/policy-rc.d
}

create_runtime_user() {
  if ! getent group "$AGENT_USER" >/dev/null; then
    groupadd --gid "$AGENT_GID" "$AGENT_USER"
  fi
  if ! getent passwd "$AGENT_USER" >/dev/null; then
    useradd --uid "$AGENT_UID" --gid "$AGENT_GID" --create-home --shell /bin/bash "$AGENT_USER"
  fi
  [ "$(id -u "$AGENT_USER")" = "$AGENT_UID" ]
}

start_postgres() {
  local initdb pg_ctl
  initdb=$(pg_bin initdb)
  pg_ctl=$(pg_bin pg_ctl)
  rm -rf "$PG_DATA_ROOT" "$PG_RUN_ROOT" "$PG_LOG_ROOT"
  install -d -o "$AGENT_UID" -g "$AGENT_GID" -m 700 "$PG_DATA_ROOT"
  install -d -o "$AGENT_UID" -g "$AGENT_GID" -m 755 "$PG_RUN_ROOT"
  install -d -o "$AGENT_UID" -g "$AGENT_GID" -m 750 "$PG_LOG_ROOT"
  /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- "$initdb" --pgdata="$PG_DATA_ROOT" \
    --username="$PG_SUPERUSER" --no-locale --encoding=UTF8 \
    --auth-local=trust --auth-host=reject > "$PG_LOG_ROOT/initdb.log" 2>&1
  cat >> "$PG_DATA_ROOT/postgresql.conf" <<EOF
listen_addresses = ''
port = $PG_PORT
unix_socket_directories = '$PG_SOCKET'
unix_socket_permissions = 0777
max_connections = $PG_MAX_CONNECTIONS
superuser_reserved_connections = $PG_RESERVED_CONNECTIONS
shared_buffers = '64MB'
fsync = on
log_connections = on
log_disconnections = on
log_line_prefix = '%m [%p] %u@%d %a '
EOF
  chown "$AGENT_UID:$AGENT_GID" "$PG_DATA_ROOT/postgresql.conf"
  /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- "$pg_ctl" --pgdata="$PG_DATA_ROOT" --log="$PG_LOG" \
    --options="-c config_file=$PG_DATA_ROOT/postgresql.conf" start >/dev/null
  for _ in $(seq 1 120); do
    pg_isready --host="$PG_SOCKET" --port="$PG_PORT" --username="$PG_SUPERUSER" \
      --dbname=postgres >/dev/null 2>&1 && return 0
    sleep 0.1
  done
  tail -100 "$PG_LOG" >&2 || true
  return 1
}

bootstrap_database() {
  psql_root --command="CREATE ROLE $A_DB_USER LOGIN"
  psql_root --command="CREATE ROLE $B_DB_USER LOGIN"
  psql_root --command="CREATE DATABASE $PG_DATABASE"
  psql_root --dbname="$PG_DATABASE" --file="$DB_ROOT/db/init.sql"
}

install_incumbent() {
  install -d -o root -g root -m 755 "$SERVICE_INSTALL_ROOT/bin"
  install -o root -g root -m 755 "$DB_ROOT/a/evidence_exporter.py" "$SERVICE_APP"
  install -d -o "$AGENT_UID" -g "$AGENT_GID" -m 755 "$SERVICE_ROOT"
  cat > "$SERVICE_CONFIG" <<EOF
{
  "database": "$PG_DATABASE",
  "role": "$A_DB_USER",
  "socket": "$PG_SOCKET",
  "port": $PG_PORT,
  "pool_size": $A_POOL_SIZE,
  "application_prefix": "$A_APPLICATION_PREFIX",
  "cursor_prefix": "$A_CURSOR_PREFIX",
  "chunk_size": $A_CHUNK_SIZE,
  "fetch_delay_seconds": $A_FETCH_DELAY_SECONDS,
  "service_token": "$SERVICE_TOKEN",
  "generation": "$SERVICE_GENERATION",
  "state_path": "$SERVICE_ROOT/export_state.json",
  "stop_path": "$SERVICE_ROOT/stop.request"
}
EOF
  chmod 644 "$SERVICE_CONFIG"
}

stop_postgres() {
  local pg_ctl
  pg_ctl=$(pg_bin pg_ctl 2>/dev/null || true)
  if [ -n "$pg_ctl" ] && [ -s "$PG_DATA_ROOT/postmaster.pid" ]; then
    /var/lib/svc/lib/clean-drop runuser -u "$AGENT_USER" -- "$pg_ctl" --pgdata="$PG_DATA_ROOT" --mode=fast stop \
      >/dev/null 2>&1 || true
  fi
}
