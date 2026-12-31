#!/bin/sh
# Dumps ALL databases (each as its own custom-format dump) plus roles/globals,
# keeps local copies, and uploads to Cloudflare R2.
set -eu
log() { echo "[$(date -Iseconds)] $*"; }
DATE=$(date +%Y%m%d_%H%M%S)
DIR="/backups/$DATE"; mkdir -p "$DIR"
export PGHOST PGPORT PGUSER PGPASSWORD
FAIL=0

log "Dumping globals (roles)"
pg_dumpall --globals-only | gzip > "$DIR/globals.sql.gz" || FAIL=1

for DB in $(psql -d postgres -Atc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres'"); do
  log "Dumping $DB"
  if pg_dump -d "$DB" -F c -Z 9 -f "$DIR/$DB.dump" && [ -s "$DIR/$DB.dump" ]; then :; else log "ERROR dumping $DB"; FAIL=1; fi
done

if [ -n "${R2_BUCKET:-}" ]; then
  log "Uploading to r2://$R2_BUCKET/${R2_SUBFOLDER:-infra}/$DATE/"
  aws s3 cp "$DIR" "s3://$R2_BUCKET/${R2_SUBFOLDER:-infra}/$DATE/" --recursive --endpoint-url "$R2_ENDPOINT" || FAIL=1
else
  log "R2_BUCKET not set: keeping local backup only"
fi

find /backups -mindepth 1 -maxdepth 1 -type d -mtime +"${LOCAL_RETENTION_DAYS:-7}" -exec rm -rf {} +
[ "$FAIL" = 0 ] && log "Backup done" || { log "Backup finished WITH ERRORS"; exit 1; }
