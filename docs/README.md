# Infra docs

| File | What it is |
|---|---|
| [gateway.md](gateway.md) | Shared public gateway: what runs, what the owner creates, cut-over order, Cloudflare checklist |
| [Dockerhelpfullcommands.md](Dockerhelpfullcommands.md) | Useful Docker commands for the server |
| This file | Step by step: Cloudflare origin certificates for the gateway |

## Cloudflare origin certificates (step by step)

The gateway ends TLS itself. Cloudflare talks to it with an **origin certificate** (free, issued by Cloudflare, trusted only by Cloudflare).
You need one per zone (domain). File names are fixed: `<zone>.pem` (certificate) and `<zone>.key` (private key), for example `zeymera.net.pem` and `zeymera.net.key`.

Zones used by the gateway: `zeymera.net` (new, needed first), `streamcircle.app`, `streamcircle.nl`, `anindapaylas.tr`, `billiardiq.com`.
Check what is already on the server before creating anything: `ls -l /etc/ssl/cloudflare`. Existing files for the other four zones can stay.

### 1. Create the certificate (repeat per zone)

1. Log in to https://dash.cloudflare.com and open the zone, for example `zeymera.net`.
2. Left menu: **SSL/TLS** -> **Origin Server** -> **Create Certificate**.
3. Choose **Generate private key and CSR with Cloudflare**. Key type: **RSA (2048)**.
4. Hostnames: keep `zeymera.net` and `*.zeymera.net` (the wildcard covers `monitor`, `fids`, `flight`, `scanner`, `textparser`).
5. Certificate validity: **15 years**. Click **Create**.
6. Cloudflare shows two text boxes. **The private key is shown only once**, so do not close the page before both are saved:
   - *Origin Certificate* -> save as `zeymera.net.pem`
   - *Private Key* -> save as `zeymera.net.key`
   Save them in a private folder on your PC (not in a git repository). Never paste the key into chat, an issue or a commit.

### 2. Set the SSL mode

**SSL/TLS** -> **Overview** -> encryption mode **Full (strict)**. Do this for every zone used by the gateway.
Also under **SSL/TLS** -> **Edge Certificates**: **Always Use HTTPS** on, minimum TLS version 1.2. **Network** -> **WebSockets** on (default).

### 3. DNS records (proxied)

In the `zeymera.net` zone: **DNS** -> **Add record**, type **A**, name `monitor`, IPv4 = the server's address, proxy status **Proxied** (orange cloud).
Repeat for `fids`, `flight`, `textparser` (and `scanner` when Scanner is deployed).

### 4. Copy the files to the server

From your PC (PowerShell or a terminal in the folder that holds the files; replace the server placeholder):

```
scp zeymera.net.pem zeymera.net.key <user>@<server>:/tmp/
```

On the server:

```bash
sudo mv /tmp/zeymera.net.pem /tmp/zeymera.net.key /etc/ssl/cloudflare/
# the gateway container runs as user 1001:1001, so group 1001 must be able to read the files
sudo chown root:1001 /etc/ssl/cloudflare/zeymera.net.pem /etc/ssl/cloudflare/zeymera.net.key
sudo chmod 640 /etc/ssl/cloudflare/zeymera.net.pem /etc/ssl/cloudflare/zeymera.net.key
ls -l /etc/ssl/cloudflare
```

Delete your local copies of the key when you are done (keep one backup in a password manager if you want).

### 5. Check the files

```bash
openssl x509 -in /etc/ssl/cloudflare/zeymera.net.pem -noout -subject -dates -ext subjectAltName
# the certificate and the key must belong together: both commands must print the same hash
openssl x509 -in /etc/ssl/cloudflare/zeymera.net.pem -noout -pubkey | sha256sum
openssl pkey -in /etc/ssl/cloudflare/zeymera.net.key -pubout | sha256sum
```

The subject alternative names must list `zeymera.net` and `*.zeymera.net`.

### 6. Then

The gateway starts when Deploy Infra runs with the three `GATEWAY_SECRET_*` secrets set (see [gateway.md](gateway.md)). A missing certificate or key file stops it
at startup with a message in `docker logs zeymera-gateway`.
