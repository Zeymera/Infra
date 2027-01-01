#!/bin/sh
# Run-once job (started hourly by host cron, see scripts/install-backup-cron.sh).
# For EVERY database: s3://<bucket>/<subfolder>/<db>/<db>_<YYYYMMDD_HH>.dump (UTC hour).
# A file that already exists on R2 is skipped, so re-runs within the hour do nothing,
# and a new database gets its own folder on its first run.
set -eu
log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"; }

if [ -z "${R2_BUCKET:-}" ] || [ -z "${R2_ENDPOINT:-}" ]; then
  log "ERROR: R2_BUCKET/R2_ENDPOINT not set"; exit 1
fi

export PGHOST PGPORT PGUSER PGPASSWORD
export AWS_ACCESS_KEY_ID="${R2_ACCESS_KEY_ID:-}" AWS_SECRET_ACCESS_KEY="${R2_SECRET_ACCESS_KEY:-}" AWS_DEFAULT_REGION="${R2_DEFAULT_REGION:-auto}"
STAMP=$(date -u +%Y%m%d_%H)
PREFIX="${R2_SUBFOLDER:-infra}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
FAIL=0

exists() { aws s3api head-object --bucket "$R2_BUCKET" --key "$1" --endpoint-url "$R2_ENDPOINT" >/dev/null 2>&1; }

upload() {  # <local file> <key>
  aws s3 cp "$1" "s3://$R2_BUCKET/$2" --endpoint-url "$R2_ENDPOINT" --only-show-errors
}

# Roles/globals (one folder for the whole server)
KEY="$PREFIX/_globals/globals_$STAMP.sql.gz"
if exists "$KEY"; then log "skip  _globals (exists)"; else
  if pg_dumpall --globals-only | gzip > "$TMP/globals.sql.gz" && upload "$TMP/globals.sql.gz" "$KEY"; then log "saved _globals -> $KEY"; else log "ERROR _globals"; FAIL=1; fi
fi

for DB in $(psql -d postgres -Atc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1"); do
  KEY="$PREFIX/$DB/${DB}_$STAMP.dump"
  if exists "$KEY"; then log "skip  $DB (exists: $KEY)"; continue; fi
  if pg_dump -d "$DB" -F c -Z 9 -f "$TMP/$DB.dump" && [ -s "$TMP/$DB.dump" ] && upload "$TMP/$DB.dump" "$KEY"; then
    log "saved $DB -> $KEY"
  else
    log "ERROR $DB"; FAIL=1
  fi
  rm -f "$TMP/$DB.dump"
done

[ "$FAIL" = 0 ] && log "Backup done" || { log "Backup finished WITH ERRORS"; exit 1; }
