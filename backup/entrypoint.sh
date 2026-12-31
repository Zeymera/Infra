#!/bin/sh
set -eu
# cron does not inherit the container env: save it for the job.
printenv | grep -E '^(PG|BACKUP_|LOCAL_|R2_|AWS_)' | sed "s/'/'\\\\''/g; s/=\(.*\)/='\1'/; s/^/export /" > /etc/backup.env
echo "${BACKUP_CRON:-0 2 * * *} . /etc/backup.env; /usr/local/bin/backup.sh >> /proc/1/fd/1 2>&1" | crontab -
[ "${BACKUP_ON_START:-false}" = "true" ] && /usr/local/bin/backup.sh || true
exec cron -f
