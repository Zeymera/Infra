#!/usr/bin/env bash
# Creates (or updates) the read-only monitoring accounts the OpenTelemetry Collector uses.
# Idempotent: safe to run on every deploy.
#   PostgreSQL: LOGIN role in the pg_monitor group + CONNECT on every database (read-only, no table access)
#   RabbitMQ  : user with the "monitoring" tag only (no vhost permissions, cannot read or write messages)
#
# The four values are read from STDIN, one per line, so they never appear in a command line on the server:
#   POSTGRES_MONITOR_USER, POSTGRES_MONITOR_PASSWORD, RABBITMQ_MONITOR_USER, RABBITMQ_MONITOR_PASSWORD
# Usage: printf '%s\n' "$PGU" "$PGP" "$RMU" "$RMP" | bash scripts/provision-monitoring.sh
set -euo pipefail

PG_CONTAINER="${PG_CONTAINER:-infra-postgres}"
RMQ_CONTAINER="${RMQ_CONTAINER:-infra-rabbitmq}"

IFS= read -r PG_USER_M; IFS= read -r PG_PASS_M; IFS= read -r RMQ_USER_M; IFS= read -r RMQ_PASS_M

for v in PG_USER_M PG_PASS_M RMQ_USER_M RMQ_PASS_M; do
  [ -n "${!v}" ] || { echo "Missing monitoring value ($v)" >&2; exit 1; }
done
for v in PG_USER_M RMQ_USER_M; do
  [[ "${!v}" =~ ^[A-Za-z0-9_]+$ ]] || { echo "$v may only contain letters, digits and _" >&2; exit 1; }
done
for v in PG_PASS_M RMQ_PASS_M; do
  case "${!v}" in *\'*|*\"*|*\\*) echo "$v must not contain ' \" or \\" >&2; exit 1 ;; esac
done

echo "PostgreSQL: provisioning monitoring role"
# The SQL (with the password) goes through stdin only.
docker exec -i "$PG_CONTAINER" sh -c 'psql -U "$POSTGRES_USER" -d postgres -v ON_ERROR_STOP=1 -q' <<SQL
\set u '$PG_USER_M'
\set p '$PG_PASS_M'
SELECT format('CREATE ROLE %I NOSUPERUSER NOCREATEDB NOCREATEROLE LOGIN', :'u')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'u') \gexec
SELECT format('ALTER ROLE %I LOGIN PASSWORD %L', :'u', :'p') \gexec
SELECT format('GRANT pg_monitor TO %I', :'u') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', datname, :'u') FROM pg_database WHERE datallowconn \gexec
SQL

echo "RabbitMQ: provisioning monitoring user"
if docker exec "$RMQ_CONTAINER" rabbitmqctl -q list_users | cut -f1 | grep -qx "$RMQ_USER_M"; then
  docker exec -e U="$RMQ_USER_M" -e P="$RMQ_PASS_M" "$RMQ_CONTAINER" sh -c 'rabbitmqctl -q change_password "$U" "$P"'
else
  docker exec -e U="$RMQ_USER_M" -e P="$RMQ_PASS_M" "$RMQ_CONTAINER" sh -c 'rabbitmqctl -q add_user "$U" "$P"'
fi
docker exec "$RMQ_CONTAINER" rabbitmqctl -q set_user_tags "$RMQ_USER_M" monitoring
echo "Monitoring accounts are ready."
