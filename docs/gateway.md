# Shared public gateway (deployment, cut-over and Cloudflare checklist)

The gateway code lives in the Gateway repo (`D:/SourceCodes/Z&M/Gateway`, YARP). Its configuration contract is in that repo's README and
`deploy/docker-compose.yml`. This file is the Infra side: how it runs, what the owner must create, and the order of the cut-over.
The gateway service is on the compose profile `gateway`, so the main stack start does not include it. **Deploy Infra** has its own step
"Start shared gateway", which runs when the three `GATEWAY_SECRET_*` secrets exist. It fails while `sc_gateway` still holds ports 80 and 443,
so stop `sc_gateway` first (cut-over below).

## What runs

One container `zeymera-gateway` on `infra-net` (alias `zeymera-gateway`), publishing host **80 -> 8080** and **443 -> 8443**:

- TLS ends here. Certificates per base domain (last two host labels) from `GATEWAY_CERT_DIR` (default `/etc/ssl/cloudflare`, read-only):
  `<base-domain>.pem` and `<base-domain>.key` for `streamcircle.app`, `anindapaylas.tr`, `streamcircle.nl`, `billiardiq.com` and `zeymera.net`
  (wildcard origin certificate: covers monitor, fids, flight, scanner, textparser).
- Routes: `gateway/routes.d/*.json` in this repo (copied from the Gateway repo), mounted read-only at `/app/routes.d`. The gateway polls the folder every 5 s.
  A broken file keeps the last good version.
- Health: `GET /health` on plain HTTP port 8080 (the compose health check). Runs as `1001:1001`; certificate files must be readable by group 1001.
- OTLP to `http://otel-collector:4317`, service `zeymera-gateway`, namespace `zeymera`.

| Host | Upstream on `infra-net` | Secret header |
|---|---|---|
| streamcircle.app, anindapaylas.tr, streamcircle.nl | `/api/*` -> `sc_streamcircle_webapi`, rest -> `sc_streamcircle_webapp` (port from `STREAMCIRCLE_PORT`) | `X-StreamCircle-Gateway` |
| billiardiq.com | `billiardiq-webapp:8080` | `X-BilliardIQ-Gateway` |
| monitor.zeymera.net | `infra-grafana:${GRAFANA_PORT}` (original Host kept) | none |
| fids.zeymera.net | `aero-fids-web:8080` | `X-Aero-Gateway` |
| flight.zeymera.net | `/flight/*` -> `aero-flight-api:8080`, rest -> `aero-flight-web:8080` | `X-Aero-Gateway` |
| textparser.zeymera.net | `aero-textparser-api:8080` | none |
| scanner.zeymera.net | commented out (Scanner not deployed) -> 404 | |
| any other host | 404, empty body | |

`www.` of the StreamCircle domains redirects (301) to the host without `www`. The Aero aliases (`aero-*`, port 8080) are set in the Aero compose (committed locally there; the parser compose service is `textparser-api`).

## What the owner creates (never in a committed file)

0. **Port variables (org variables, no port number is hard-coded anywhere):** `STREAMCIRCLE_PORT`, `BILLIARDIQ_PORT`, `GRAFANA_PORT`, `AERO_FLIGHT_PORT`, `AERO_FIDS_PORT`,
   `AERO_TEXTPARSER_PORT`, `AERO_SCANNER_PORT` (empty while the Scanner route is commented out), plus `GATEWAY_CONTAINER_HTTP_PORT` and `GATEWAY_CONTAINER_HTTPS_PORT`
   (the container side of the host ports 80 and 443). Deploy Infra stops early with a clear message when `GRAFANA_PORT` or the two gateway container ports are missing.
   The route files use them as `${NAME_PORT}` placeholders; a missing or invalid one makes a route file invalid and the gateway refuses to start.

1. **Three gateway secrets** (min 16 characters), as org secrets shared with the Infra repo:
   `GATEWAY_SECRET_AERO`, `GATEWAY_SECRET_STREAMCIRCLE`, `GATEWAY_SECRET_BILLIARDIQ`. Each must equal `Gateway__SharedSecret` of that project's services.
   The gateway refuses to start when one is missing. The Infra deploy writes them into the server's `.env` (same as the other secrets).
2. **Image:** fixed in `docker-compose.yml` as `ghcr.io/zeymera/gateway:latest` (no variable). **Deploy Infra builds and pushes it itself**: it checks out the GitHub repo
   `Zeymera/Gateway` (it must exist and be readable with the workflow token, for example public), builds its Dockerfile, pushes `:latest` and `:<commit>` to GHCR, and the server
   pulls it with a short-lived login (removed again right after). No extra secret or variable is needed. Until `Zeymera/Gateway` exists on GitHub the build step fails.
3. **Certificates** copied to `/etc/ssl/cloudflare` on the server (`scp`), group 1001 readable: the four existing ones, plus `zeymera.net.pem/.key`.
   `anindapaylas.tr.pem` and `anindapaylas.tr.key` are the same names the old StreamCircle gateway already used.
4. **Grafana root URL.** The gateway keeps the original Host, so Grafana must know its public address:
   `GF_SERVER_ROOT_URL=https://monitor.zeymera.net` on the Grafana container (logins, redirects and cookies break without it). Grafana has no
   host allow-list by default, so nothing else is needed. The owner removed the Infra variable `GRAFANA_APP_URL` earlier and provides this value
   elsewhere: make sure it is set before step 2 of the cut-over. Advice: Cloudflare Access in front of `monitor.zeymera.net`.
5. Optional: `Gateway__TrustedProxies__0..n` (the Cloudflare ranges whose `CF-Connecting-IP` is believed). Without it, client addresses are the proxy
   addresses and the rate limit counts per proxy address. Take the current ranges from https://www.cloudflare.com/ips/; not set by Infra yet.

## Cloudflare checklist (owner; nothing is changed from here)

1. Zone `zeymera.net` in the account (nameservers changed at the registrar).
2. **SSL/TLS mode Full (strict)** on every zone: `zeymera.net`, `streamcircle.app`, `streamcircle.nl`, `anindapaylas.tr`, `billiardiq.com`.
3. **Origin certificate** per zone covering the apex and `*.<zone>` (SSL/TLS, Origin Server), saved as `<zone>.pem` and `<zone>.key`.
4. **DNS, proxied (orange cloud)**: `monitor`, `fids`, `flight`, `textparser` (and `scanner` later) in `zeymera.net`, A record to the server. The other zones already have theirs.
5. **Always Use HTTPS** on, minimum TLS 1.2, **WebSockets** on (default; Grafana Live).
6. Hardening: Authenticated Origin Pulls; allow 80/443 only from Cloudflare ranges (Docker bypasses `ufw`: use the `DOCKER-USER` chain).

## Who holds 80 and 443 today

From the repositories (not checked on the server, there is no SSH from here): the **StreamCircle gateway `sc_gateway`** publishes `80:8080` and `443:8443`.
BilliardIQ's `billiardiq-webapp` publishes its own TLS port (`${BIND_ADDRESS}:${HTTPS_PORT}:8443`) and `127.0.0.1:${APP_PORT}:8080`, not 80/443.
Aero is not deployed. Confirm on the server first: `ss -tlnp | grep -E ':(80|443|8443) '` and `docker ps --format '{{.Names}} {{.Ports}}'`.

## Cut-over order (nothing is removed from the old gateways until the owner has tested)

1. **Prepare** (no traffic changes): Infra deployed; secrets, the gateway image, certificates and the Grafana root URL in place; Cloudflare checklist done for the new names.
   Copy the three Infra secrets to the server by running **Deploy Infra**.
2. **Test on spare ports:** `GATEWAY_HTTP_PORT=8088 GATEWAY_HTTPS_PORT=8448 docker compose --profile gateway up -d gateway`, then for each host
   `curl -k --resolve <host>:8448:127.0.0.1 https://<host>:8448/` and an unknown host (expect 404). Cloudflare cannot reach these ports, so this is a local test only.
   Check `docker logs zeymera-gateway` (missing secret or certificate stops it with a message).
3. **Switch 80/443 from `sc_gateway` to `zeymera-gateway`** (short gap, seconds): `docker stop sc_gateway`, then
   `docker compose --profile gateway up -d --force-recreate gateway` without the port overrides. Check streamcircle.app, billiardiq.com (still on its own port), monitor.zeymera.net.
   **Rollback:** `docker compose --profile gateway stop gateway && docker start sc_gateway`.
4. **Make it stick (StreamCircle repo, not Infra):** remove the gateway service from StreamCircle's compose. Until then do not redeploy StreamCircle, or `sc_gateway` takes the ports back.
5. **BilliardIQ:** billiardiq.com already goes through the new gateway (route `billiardiq-webapp:8080`, it must be on `infra-net`, alias is set). After the owner has tested, BilliardIQ stops publishing its own TLS port.
6. **Aero** when deployed: its aliases on `infra-net`, Aero publishes nothing itself; then `flight`, `fids`, `textparser`, `scanner` work.
7. Later cleanup: StreamCircle's old `monitoring.streamcircle.app` Grafana route (PR #30) is replaced by `monitor.zeymera.net`.

## Not verified

The gateway image has not been built or run; the compose service is validated with `docker compose config` only. Real Cloudflare, WebSocket through the gateway,
Grafana behind the gateway and the route reload on a Docker bind mount are untested, as in the Gateway report.
