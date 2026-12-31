#!/bin/sh
set -eu
echo "${BACKUP_CRON:-0 2 * * *} /usr/local/bin/backup.sh >> /proc/1/fd/1 2>&1" > /etc/crontabs/root
[ "${BACKUP_ON_START:-false}" = "true" ] && /usr/local/bin/backup.sh || true
exec crond -f -l 8
