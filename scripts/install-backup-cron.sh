#!/bin/sh
# Run once on the server (as root) from the Infra checkout: installs an hourly cron job.
# The backup container only exists while it runs (compose profile "backup").
set -eu
DIR=$(cd "$(dirname "$0")/.." && pwd)
cat > /etc/cron.d/infra-backup <<CRON
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 * * * * root flock -n /tmp/infra-backup.lock docker compose -f $DIR/docker-compose.yml --env-file $DIR/.env --profile backup run --rm postgres-backup >> /var/log/infra-backup.log 2>&1
CRON
chmod 644 /etc/cron.d/infra-backup
echo "Installed /etc/cron.d/infra-backup (hourly). Log: /var/log/infra-backup.log"
