# Infra

Shared infrastructure for all Z&M projects: Postgres, RabbitMQ, Prometheus, Grafana.

## Run
    cp .env.example .env   # set passwords
    docker compose up -d

## Network
All services run on the Docker network `infra-net` (name set by `INFRA_NETWORK_NAME` in `.env`).
Other projects join it instead of running their own Postgres/RabbitMQ:

    services:
      app:
        environment:
          DB_HOST: infra-postgres        # port 5432
          RABBITMQ_HOST: infra-rabbitmq  # port 5672
        networks: [infra-net]
    networks:
      infra-net:
        external: true
        name: ${INFRA_NETWORK_NAME:-infra-net}

Hostnames: `infra-postgres`, `infra-rabbitmq`, `infra-prometheus`, `infra-grafana`.
Start Infra first (it creates the network).

## Networks
- `infra-net`: Postgres and RabbitMQ (apps join this one).
- `infra-monitoring`: Prometheus and Grafana. Prometheus is also on `infra-net` to scrape; Grafana is auto-provisioned with a Prometheus data source.

## App databases
`postgres/create-app-databases.sh` creates app databases/roles (currently `streamcircle` / `sc_user`, password from `STREAMCIRCLE_DB_PASSWORD`). It runs on first init; for an existing volume run:
`docker exec infra-postgres /docker-entrypoint-initdb.d/10-create-app-databases.sh`

## Backups
The `postgres-backup` container dumps **every database** (one custom-format `.dump` each, plus roles in `globals.sql.gz`) on `BACKUP_CRON` (default 02:00), keeps `LOCAL_RETENTION_DAYS` of local copies in volume `backup_data`, and uploads to Cloudflare R2 when `R2_BACKUP_*` is set. New databases are picked up automatically.
Restore: `pg_restore -U postgres -d <db> --clean --if-exists <file>.dump`
