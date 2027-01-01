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


## Ollama
Keep-alive -1 keeps models loaded; parallelism 1 (from StreamCircle). StreamCircle uses `qwen3:1.7b`: `docker exec infra-ollama ollama pull qwen3:1.7b`.

`infra-ollama` (pinned `ollama/ollama:0.40.26`) serves LLMs on the `infra-net` network at `http://infra-ollama:11434`. Models are stored in volume `ollama_data`. Pull a model: `docker exec infra-ollama ollama pull <model>`. CPU only by default; for an NVIDIA GPU add a `deploy.resources.reservations.devices` entry.

## Per-app monitoring (one Prometheus + one Grafana)
Apps are separated by an **`app` label**, not by separate instances.
1. **Metrics:** add `prometheus/targets/<app>.yml` (see `example.yml.disabled`) with `labels: { app: <name>, service: <svc> }`. The target must be reachable on `infra-net`. Prometheus reloads it automatically.
2. **Dashboards:** put JSON in `grafana/dashboards/<app>/`; each sub-folder becomes a Grafana folder. Filter panels with the `$app` variable / `{app="<name>"}` (see `grafana/dashboards/infra/apps-overview.json`).
3. Restrict people per app with Grafana teams and folder permissions (UI).

## Backups (hourly job, not an always-on container)
`postgres-backup` is a run-once container (compose profile `backup`). Host cron starts it every hour (`scripts/install-backup-cron.sh`, also run by the deploy workflow), it exits when done, so nothing idles in between.
For **every database** it writes `s3://<bucket>/<db>/<db>_<YYYYMMDD_HH>.dump` (UTC hour, custom format) plus roles in `_globals/`. A file that already exists on R2 is skipped, and a new database gets its own folder on its first run. R2 settings are required. Keep old backups in check with an R2 lifecycle rule (e.g. delete after N days).
Manual run: `docker compose --profile backup run --rm postgres-backup`. Log: `/var/log/infra-backup.log`.
Restore: `pg_restore -U postgres -d <db> --clean --if-exists <file>.dump`

## Deploy (GitHub Actions)
Actions -> **Deploy Infra** -> Run workflow. It copies the repo to `/opt/infra` on the server over SSH, writes `.env` from secrets/variables, runs `docker compose up -d --build --wait`, and installs the hourly backup cron.
Secrets: `SSH_PRIVATE_KEY`, `POSTGRES_PASSWORD`, `RABBITMQ_PASSWORD`, `GRAFANA_ADMIN_PASSWORD`, `R2_BACKUP_ACCESS_KEY_ID`, `R2_BACKUP_SECRET_ACCESS_KEY`. Variables: `SSH_HOST`, `SSH_USER`, `DATABASE_NETWORK`, `POSTGRES_PORT`, `R2_BACKUP_BUCKET`, `R2_BACKUP_ENDPOINT`, `R2_DEFAULT_REGION` (default `auto`). Avoid `'` in passwords (values are single-quoted in `.env`).

## Published ports
All host ports bind to `127.0.0.1` (not public). Apps use the container ports over `infra-net`. For admin access use an SSH tunnel, e.g. `ssh -L 3000:127.0.0.1:3000 root@<server>` for Grafana, or put a reverse proxy with TLS in front. If the host port is taken (e.g. an old Postgres on 5432), change `POSTGRES_PORT`.

## Migrating an existing Postgres container into Infra
`bash scripts/migrate-postgres.sh <source-container> [target-container]` (target defaults to `infra-postgres`) copies **all roles (with password hashes) and all databases** from another Postgres container, then compares row counts per table. Example: `bash scripts/migrate-postgres.sh sc_postgres`.
The source is only read. Stop the apps writing to it first. Databases that already exist on the target are skipped, so the script can be re-run safely. Afterwards point each app at `infra-postgres:5432` on `infra-net` and retire the old container.

## Application database and users
The deploy runs `postgres-provision` (idempotent) which creates `APP_DATABASE_NAME` with two non-superuser roles:
- `APP_DATABASE_MIGRATOR_USER`: owns the database and its schema, so it can run DML and DDL (migrations).
- `APP_DATABASE_USER`: read/write data only (SELECT/INSERT/UPDATE/DELETE, sequences), no DDL. Tables the migrator creates later are granted to it automatically.

Both users can connect **only** to `APP_DATABASE_NAME`: `scripts/render-pg-hba.sh` writes a `pg_hba.conf` (mounted into Postgres) that rejects them for every other database, while all other roles keep normal access. Variables: `APP_DATABASE_NAME`, `APP_DATABASE_USER`, `APP_DATABASE_MIGRATOR_USER`. Secrets: `APP_DATABASE_PASSWORD`, `APP_DATABASE_MIGRATOR_PASSWORD`. Manual run: `docker compose --profile provision run --rm postgres-provision`. Names must be lowercase `a-z 0-9 _`.
