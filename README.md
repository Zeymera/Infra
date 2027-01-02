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


## Observability (OpenTelemetry Collector, Loki, Tempo, Prometheus, Grafana)

Apps send **only OpenTelemetry (OTLP)** to the collector and never know the final receivers:

- Network: `infra-net` (name from `INFRA_NETWORK_NAME`), host name `otel-collector`.
- OTLP gRPC `http://otel-collector:4317`, OTLP HTTP `http://otel-collector:4318`. Not published to the host or the internet.
- App setting: `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4317` (or `:4318` with `OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf`), and `OTEL_SERVICE_NAME`, `OTEL_RESOURCE_ATTRIBUTES=service.namespace=<app>,deployment.environment.name=production`.

Routing: logs go to Loki, traces to Tempo, metrics to Prometheus (remote write, with exemplars). Grafana links them by the W3C trace id (32 hex characters): a log line opens its trace in Tempo, a trace opens its logs and metrics, and metric exemplars open the trace.

- **Retention: 3 days** for Loki, Tempo and Prometheus. Prometheus also has a size cap (`PROMETHEUS_RETENTION_SIZE`, default 2GB). Loki limits ingest volume; Tempo limits trace size.
- **Traces:** only requests slower than **500 ms** are kept (tail sampling in `otel-collector/config.yml`, `threshold_ms`). Fast requests are dropped, so their logs have a trace id that is not found in Tempo.
- Grafana stays private (SSH tunnel or the configured `GRAFANA_APP_URL`); Loki, Tempo and the collector publish no ports.
- Metrics from the collector carry the labels `service_name`, `service_namespace` (the app) and `deployment_environment_name`.

### PostgreSQL and RabbitMQ metrics (optional)

The collector pulls PostgreSQL and RabbitMQ metrics every 60 s with **read-only monitoring accounts**. You only choose the names and passwords; the deploy creates the accounts (`scripts/provision-monitoring.sh`, idempotent, values go through stdin):

- Passwords: org secrets `POSTGRES_MONITOR_PASSWORD` and `RABBITMQ_MONITOR_PASSWORD` (no `'`, `"` or `\`).
- Names: `POSTGRES_MONITOR_USER` and `RABBITMQ_MONITOR_USER`, as org variables or secrets (letters, digits and `_` only).
- PostgreSQL account: not a superuser, in the `pg_monitor` group, `CONNECT` on every database, no table access. RabbitMQ account: `monitoring` tag only, no vhost permissions.
- When all four values exist the deploy creates the accounts and enables `otel-collector/infra-pull.yml`; otherwise the pulling is off. A database created later gets `CONNECT` on the next deploy.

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
Secrets: `SSH_PRIVATE_KEY`, `SSH_HOST`, `SSH_USER`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `RABBITMQ_PASSWORD`, `GRAFANA_ADMIN_PASSWORD`, `R2_BACKUP_ACCESS_KEY_ID`, `R2_BACKUP_SECRET_ACCESS_KEY`. Variables: `SSH_PORT`, `INFRA_NETWORK_NAME`, `MONITORING_NETWORK_NAME`, `POSTGRES_PORT`, `R2_BACKUP_BUCKET`, `R2_BACKUP_ENDPOINT`, `R2_DEFAULT_REGION` (default `auto`), `GRAFANA_APP_URL` (public Grafana URL, default `http://localhost:3000`). Avoid `'` in passwords (values are single-quoted in `.env`).

## Published ports
All host ports bind to `127.0.0.1` (not public). Apps use the container ports over `infra-net`. For admin access use an SSH tunnel, e.g. `ssh -L 3000:127.0.0.1:3000 root@<server>` for Grafana, or put a reverse proxy with TLS in front. If the host port is taken (e.g. an old Postgres on 5432), change `POSTGRES_PORT`.

## Migrating an existing Postgres container into Infra
`bash scripts/migrate-postgres.sh <source-container> [target-container]` (target defaults to `infra-postgres`) copies **all roles (with password hashes) and all databases** from another Postgres container, then compares row counts per table. Example: `bash scripts/migrate-postgres.sh sc_postgres`.
The source is only read. Stop the apps writing to it first. Databases that already exist on the target are skipped, so the script can be re-run safely. Afterwards point each app at `infra-postgres:5432` on `infra-net` and retire the old container.
