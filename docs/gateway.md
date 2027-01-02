# Shared public gateway (design, cut-over and Cloudflare checklist)

Status: design only, kept local. The code is being written in `D:/SourceCodes/Z&M/Gateway` (YARP). Names and variables below marked
**(contract)** follow that project's configuration contract and must be checked when it is final.

## What runs where

One container `zeymera-gateway` (compose service `gateway`, profile `gateway`) on the shared network `infra-net`:

- Publishes **80 and 443** on the host (TLS ends here, Cloudflare origin certificates per base domain).
- Reads certificates from `GATEWAY_CERT_DIR` (default `/etc/ssl/cloudflare`, read-only): `<base-domain>.pem` and `<base-domain>.key`,
  base domain = last two host labels. `zeymera.net` covers `monitor`, `fids`, `flight`, `scanner`.
- Reads route files from `./gateway/routes.d` (read-only) **(contract)**.
- Sends OTLP to `http://otel-collector:4317` (`OTEL_SERVICE_NAME=zeymera-gateway`, `service.namespace=zeymera`).
- Health check on `/health` **(contract: port and scheme)**.

| Host | Destination (inside `infra-net`) |
|---|---|
| streamcircle.app, anindapaylas.net, streamcircle.nl | StreamCircle webapp / webapi (alias `streamcircle-webapp`, `streamcircle-webapi`) |
| billiardiq.com | `billiardiq-webapp:8080` (alias set in BilliardIQ compose) |
| monitor.zeymera.net | `infra-grafana:3000` |
| fids.zeymera.net, flight.zeymera.net | Aero fids-web, flight-web and API (not deployed yet) |
| scanner.zeymera.net | Aero Scanner API (not deployed yet) |
| any other host | 404 |

Every destination must be on `infra-net` (alias or container name). The gateway reaches nothing through the host.

## Image and secrets

- Image: `GATEWAY_IMAGE` (for example `ghcr.io/zeymera/gateway:<tag>`); the GitHub repo comes later. The server needs `docker login ghcr.io`
  once with a `read:packages` token (the server already pulls StreamCircle images from GHCR, so this exists today).
- Certificates are **never** committed or uploaded by the workflow: the owner copies the `.pem`/`.key` files to `/etc/ssl/cloudflare` on the
  server (`scp`), readable by group 1001 (the gateway runs as `1001:1001`, same as the StreamCircle gateway today).
- Per-project secrets stay in the project's own compose and deploy. `routes.d` holds routes only.

## Grafana behind the gateway

- Grafana needs its public address as root URL: `GF_SERVER_ROOT_URL=https://monitor.zeymera.net` (logins, redirects and cookies break
  without it). Grafana has no host allow-list by default, so no extra allowed-host setting is needed.
- The Infra variable `GRAFANA_APP_URL` was removed on the owner's instruction; the owner provides the root URL to Grafana. **Open:** decide
  where (a Grafana environment value in the deploy) before the cut-over. The route itself needs no Grafana change.
- Grafana stays on `infra-net` (already the case) so the gateway reaches `infra-grafana:3000`. Its host port stays on `127.0.0.1`.
- Advice: put Cloudflare Access (or IP allow rules) in front of `monitor.zeymera.net`; Grafana has its own login but is then public.

## What listens on 80 and 443 today

From the repositories (not checked on the server, no SSH from here): the **StreamCircle gateway `sc_gateway`** publishes `80:8080` and
`443:8443`. **BilliardIQ** `Scoreboard.WebApp` publishes its own TLS port (`${BIND_ADDRESS}:${HTTPS_PORT}:8443`) and `127.0.0.1:${APP_PORT}:8080`,
not 80/443. **Aero** is not deployed; its docs assume loopback ports 8080/8081/8082 behind a host proxy. Confirm with `ss -tlnp | grep -E ':(80|443|8443) '` and `docker ps --format '{{.Names}} {{.Ports}}'`.

## Cut-over order (short downtime, rollback at every step)

0. Before: Infra deployed (collector, Grafana on `infra-net`); certificates for every domain present in `/etc/ssl/cloudflare`; Cloudflare checklist done for the new names.
1. **Start the gateway on spare ports** (no traffic): `GATEWAY_HTTP_PORT=8088 GATEWAY_HTTPS_PORT=8448 docker compose --profile gateway up -d gateway`.
   Test every host with `curl --resolve <host>:8448:127.0.0.1 https://<host>:8448/ -k`, and an unknown host (expect 404).
2. **Cut-over StreamCircle** (the container that gives up the ports is `sc_gateway`): stop it (`docker stop sc_gateway`), recreate the new gateway on 80/443
   (`docker compose --profile gateway up -d gateway` without the port overrides). Check `streamcircle.app`, `monitor.zeymera.net`.
   **Rollback:** `docker compose stop gateway && docker start sc_gateway` (seconds).
3. **Make the change permanent in StreamCircle** (its repo, not Infra): remove the gateway service from its compose and deploy, so a later StreamCircle deploy does not start `sc_gateway` and take the ports back. Until then, do not redeploy StreamCircle.
4. **BilliardIQ:** add the `billiardiq.com` route to `billiardiq-webapp:8080` (already on `infra-net`), check, then BilliardIQ stops publishing its own TLS port in its compose.
   Until that step billiardiq.com keeps working through its own port.
5. **Grafana:** `monitor.zeymera.net` works from step 2 on (set the root URL first, see above). Remove the old `monitoring.streamcircle.app` route (StreamCircle PR #30) in StreamCircle later.
6. **Aero** last, when it is deployed: routes for `fids`, `flight`, `scanner`; Aero publishes nothing itself.

## Cloudflare checklist (for the owner; nothing is changed from here)

1. Zone `zeymera.net` in the account (nameservers changed at the registrar).
2. **SSL/TLS mode: Full (strict)** on every zone (`zeymera.net`, `streamcircle.app`, `streamcircle.nl`, `anindapaylas.net`, `billiardiq.com`).
3. **Origin certificate** (SSL/TLS → Origin Server) per zone, covering the apex and `*.<zone>`: save as `<zone>.pem` and `<zone>.key`, copy to `/etc/ssl/cloudflare` on the server.
   `zeymera.net` is new; the others exist (check they are still valid and cover the names in use).
4. **DNS (proxied, orange cloud)**: `monitor`, `fids`, `flight`, `scanner` in `zeymera.net`, A record to the server's IP. The other zones already have theirs.
5. **Always Use HTTPS** on, **minimum TLS 1.2**, **WebSockets** on (default; needed by Grafana Live and the web apps).
6. Optional hardening: Authenticated Origin Pulls; allow 80/443 only from Cloudflare IP ranges (Docker bypasses `ufw`, so use the `DOCKER-USER` chain);
   Cloudflare Access on `monitor.zeymera.net`.
7. Ports: Cloudflare proxies 80 and 443 (and 8443), so the spare-port test in step 1 must be done with `curl --resolve`, not through Cloudflare.
