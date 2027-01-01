#!/bin/bash
# Copy ALL roles (with password hashes) and ALL databases from one Postgres
# container into another one (default: infra-postgres), then compare row counts.
#
#   bash scripts/migrate-postgres.sh <source-container> [target-container]
#   e.g. bash scripts/migrate-postgres.sh sc_postgres
#
# - The source is only read, never modified.
# - Stop the apps that write to the source first, so the copy is consistent.
# - Databases that already exist on the target are skipped (never overwritten).
# - Works with containers only (docker exec over the local socket); no passwords needed.
set -euo pipefail

SRC=${1:?usage: migrate-postgres.sh <source-container> [target-container]}
DST=${2:-infra-postgres}
log() { echo "[$(date -u +%H:%M:%S)] $*"; }

SU=$(docker exec "$SRC" printenv POSTGRES_USER)
DU=$(docker exec "$DST" printenv POSTGRES_USER)
src() { docker exec "$SRC" psql -U "$SU" -d "${2:-postgres}" -Atq -c "$1"; }
dst() { docker exec "$DST" psql -U "$DU" -d "${2:-postgres}" -Atq -c "$1"; }

# Row count of every table, sorted, for a before/after comparison.
counts() {  # <container> <user> <db>
  docker exec -i "$1" psql -U "$2" -d "$3" -Atq <<'SQL'
SELECT format('SELECT %L, count(*) FROM %I.%I', schemaname||'.'||tablename, schemaname, tablename)
FROM pg_tables WHERE schemaname NOT IN ('pg_catalog','information_schema') ORDER BY 1 \gexec
SQL
}

log "Source: $SRC (user $SU)   Target: $DST (user $DU)"

# 1) Roles. Lines for the target's own superuser are dropped so its password is kept.
log "Copying roles"
docker exec "$SRC" pg_dumpall -U "$SU" --globals-only \
  | grep -vE "^(CREATE|ALTER) ROLE \"?${DU}\"?[ ;]" \
  | docker exec -i "$DST" psql -U "$DU" -d postgres -q 2>&1 \
  | grep -v "already exists" || true

# 2) Databases
FAIL=0
while IFS= read -r DB; do
  [ -n "$DB" ] || continue
  if [ "$(dst "SELECT 1 FROM pg_database WHERE datname = '${DB//\'/\'\'}'")" = "1" ]; then
    log "SKIP  $DB (already exists on target)"; continue
  fi
  log "COPY  $DB"
  docker exec "$SRC" pg_dump -U "$SU" -Fc -d "$DB" \
    | docker exec -i "$DST" pg_restore -U "$DU" -C -d postgres --exit-on-error
  if diff <(counts "$SRC" "$SU" "$DB") <(counts "$DST" "$DU" "$DB") >/dev/null; then
    log "OK    $DB (row counts match)"
  else
    log "MISMATCH $DB (row counts differ)"; FAIL=1
  fi
done < <(src "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1")

[ "$FAIL" = 0 ] && log "Migration finished OK" || { log "Migration finished WITH MISMATCHES"; exit 1; }
