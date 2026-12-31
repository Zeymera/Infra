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

# Remote storage is the destination: upload is required.
if [ -z "${R2_BUCKET:-}" ] || [ -z "${R2_ENDPOINT:-}" ]; then
  log "ERROR: R2_BUCKET/R2_ENDPOINT not set - refusing to keep backups only locally"
  exit 1
fi
log "Uploading to r2://$R2_BUCKET/${R2_SUBFOLDER:-infra}/$DATE/"
if aws s3 cp "$DIR" "s3://$R2_BUCKET/${R2_SUBFOLDER:-infra}/$DATE/" --recursive --endpoint-url "$R2_ENDPOINT"; then
  log "Upload completed"
else
  log "ERROR: upload failed, local copy kept in $DIR"; FAIL=1
fi

# Local copies are only a short-term buffer. Remove after a successful upload
# when LOCAL_RETENTION_DAYS=0, otherwise prune by age.
if [ "$FAIL" = 0 ] && [ "${LOCAL_RETENTION_DAYS:-0}" = "0" ]; then rm -rf "$DIR"
else find /backups -mindepth 1 -maxdepth 1 -type d -mtime +"${LOCAL_RETENTION_DAYS:-0}" -exec rm -rf {} +; fi
[ "$FAIL" = 0 ] && log "Backup done" || { log "Backup finished WITH ERRORS"; exit 1; }
