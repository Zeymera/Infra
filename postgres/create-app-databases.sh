#!/bin/sh
# Idempotent: creates app databases/roles on the shared Postgres.
# Runs automatically on first init (mounted in /docker-entrypoint-initdb.d).
# For an existing volume run it manually:
#   docker exec infra-postgres /docker-entrypoint-initdb.d/10-create-app-databases.sh
set -eu
create_app() {  # name user password
  db="$1"; usr="$2"; pw="$3"
  [ -n "$pw" ] || { echo "skip $db: no password set"; return 0; }
  psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres <<SQL
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', '$usr', '$pw')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$usr') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', '$db', '$usr')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '$db') \gexec
SQL
}
create_app streamcircle sc_user "${STREAMCIRCLE_DB_PASSWORD:-}"
