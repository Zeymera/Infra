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
