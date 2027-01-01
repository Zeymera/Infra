#!/bin/bash
# Idempotent. Creates/updates the application database and its two roles:
#   migrator  owns the database and its schema: DML + DDL
#   app       read/write data only (SELECT/INSERT/UPDATE/DELETE, sequences), no DDL
# Neither role is a superuser. Access to other databases is blocked in pg_hba.conf
# (see scripts/render-pg-hba.sh). Runs as the Postgres superuser via the
# postgres-provision service: docker compose --profile provision run --rm postgres-provision
set -euo pipefail
: "${APP_DATABASE_NAME:?}" "${APP_DATABASE_USER:?}" "${APP_DATABASE_PASSWORD:?}"
: "${APP_DATABASE_MIGRATOR_USER:?}" "${APP_DATABASE_MIGRATOR_PASSWORD:?}"
for v in "$APP_DATABASE_NAME" "$APP_DATABASE_USER" "$APP_DATABASE_MIGRATOR_USER"; do
  [[ "$v" =~ ^[a-z_][a-z0-9_]*$ ]] || { echo "invalid name '$v' (use a-z 0-9 _)"; exit 1; }
done
[ "$APP_DATABASE_USER" != "$APP_DATABASE_MIGRATOR_USER" ] || { echo "app and migrator users must differ"; exit 1; }

PSQL=(psql -X -q -v ON_ERROR_STOP=1 -v "db=$APP_DATABASE_NAME" -v "app=$APP_DATABASE_USER" \
      -v "apppw=$APP_DATABASE_PASSWORD" -v "mig=$APP_DATABASE_MIGRATOR_USER" -v "migpw=$APP_DATABASE_MIGRATOR_PASSWORD")

echo "Roles and database"
"${PSQL[@]}" -d postgres <<'SQL'
SELECT format('CREATE ROLE %I LOGIN', :'mig') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'mig') \gexec
SELECT format('CREATE ROLE %I LOGIN', :'app') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'app') \gexec
SELECT format('ALTER ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD %L', :'mig', :'migpw') \gexec
SELECT format('ALTER ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD %L', :'app', :'apppw') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'mig') WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db') \gexec
SELECT format('ALTER DATABASE %I OWNER TO %I', :'db', :'mig') \gexec
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'db') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'db', :'app') \gexec
SQL

echo "Schema privileges in $APP_DATABASE_NAME"
"${PSQL[@]}" -d "$APP_DATABASE_NAME" <<'SQL'
-- objects that already exist (e.g. a migrated database) move to the migrator
SELECT format('ALTER %s %I.%I OWNER TO %I',
              CASE c.relkind WHEN 'S' THEN 'SEQUENCE' WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' ELSE 'TABLE' END,
              n.nspname, c.relname, :'mig')
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind IN ('r','p','S','v','m')
  AND pg_get_userbyid(c.relowner) <> :'mig'
  -- sequences owned by a column follow their table
  AND NOT (c.relkind = 'S' AND EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype IN ('a','i'))) \gexec
SELECT format('ALTER SCHEMA public OWNER TO %I', :'mig') \gexec
REVOKE ALL ON SCHEMA public FROM PUBLIC;
SELECT format('GRANT USAGE ON SCHEMA public TO %I', :'app') \gexec
SELECT format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO %I', :'app') \gexec
SELECT format('GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO %I', :'app') \gexec
-- tables/sequences the migrator creates later are usable by the app user automatically
SELECT format('ALTER DEFAULT PRIVILEGES FOR ROLE %I IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO %I', :'mig', :'app') \gexec
SELECT format('ALTER DEFAULT PRIVILEGES FOR ROLE %I IN SCHEMA public GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO %I', :'mig', :'app') \gexec
SQL

psql -X -q -d postgres -c "SELECT pg_reload_conf()" >/dev/null
echo "Done: database=$APP_DATABASE_NAME app=$APP_DATABASE_USER migrator=$APP_DATABASE_MIGRATOR_USER"
