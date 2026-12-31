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

## Backups
The `postgres-backup` container dumps **every database** (one custom-format `.dump` each, plus roles in `globals.sql.gz`) on `BACKUP_CRON` (default 02:00) and uploads them to Cloudflare R2 (`R2_BACKUP_*` required; the container refuses to run backups without them). Local copies are deleted after a successful upload unless `LOCAL_RETENTION_DAYS` > 0; a failed upload keeps the local copy. New databases are picked up automatically.
Restore: `pg_restore -U postgres -d <db> --clean --if-exists <file>.dump`

## Ollama
Keep-alive -1 keeps models loaded; parallelism 1 (from StreamCircle). StreamCircle uses `qwen3:1.7b`: `docker exec infra-ollama ollama pull qwen3:1.7b`.

`infra-ollama` (pinned `ollama/ollama:0.40.26`) serves LLMs on the `infra-net` network at `http://infra-ollama:11434`. Models are stored in volume `ollama_data`. Pull a model: `docker exec infra-ollama ollama pull <model>`. CPU only by default; for an NVIDIA GPU add a `deploy.resources.reservations.devices` entry.

## Per-app monitoring (one Prometheus + one Grafana)
Apps are separated by an **`app` label**, not by separate instances.
1. **Metrics:** add `prometheus/targets/<app>.yml` (see `example.yml.disabled`) with `labels: { app: <name>, service: <svc> }`. The target must be reachable on `infra-net`. Prometheus reloads it automatically.
2. **Dashboards:** put JSON in `grafana/dashboards/<app>/`; each sub-folder becomes a Grafana folder. Filter panels with the `$app` variable / `{app="<name>"}` (see `grafana/dashboards/infra/apps-overview.json`).
3. Restrict people per app with Grafana teams and folder permissions (UI).
