# Deploy reference

Background for the [deploy runbook](deploy.md). The runbook has the steps; this file has the detail behind them.

## Contents

- [Image tags and digests](#image-tags-and-digests)
- [Secrets](#secrets): the `.env.prod` file and `init-env.sh`
- [Where secrets live](#where-secrets-live)
- [Internal TLS](#internal-tls)
- [Rotate the internal credentials](#rotate-the-internal-credentials)
- [Database roles](#database-roles)
- [Clock](#clock)
- [DNS and TLS](#dns-and-tls)
- [Client address and private-net](#client-address-and-private-net)
- [IPv6 on public-net](#ipv6-on-public-net)
- [Brevo (OTP e-mail)](#brevo-otp-e-mail)
- [Google sign-in](#google-sign-in)
- [Logs](#logs)
- [PDF timeout settings](#pdf-timeout-settings)
- [New settings between versions](#new-settings-between-versions)
- [What upgrade.sh does, by hand](#what-upgradesh-does-by-hand)
- [Staging acceptance checklist](#staging-acceptance-checklist)

## Image tags and digests

Images are `ghcr.io/<owner>/<repo>/cre-api`, `cre-worker`, `cre-migrate` and `cre-web`. `IMAGE_REGISTRY` in `.env.prod` is `ghcr.io/<owner>/<repo>`.

- `IMAGE_TAG` takes a release version (`v1.4.0`, pre-release allowed) or a full 40-character SHA. [`deploy.sh`](../../deploy/backup/deploy.sh) refuses `latest`, branch names and short SHAs.
- A release run adds the version tag to the images of that commit, so the version and the SHA name the same digest. If the commit has no images yet, one build pushes both tags.
- A tag in GHCR can be moved; a digest cannot. `deploy.sh pull` resolves `IMAGE_TAG` to the digest of each image and writes them to `.env.digests`. Compose runs `image@sha256:...` from that file, so what runs never changes behind your back.
- `deploy.sh up` appends each deploy (time, tag, commit, four digests) to `.env.digests.log`.
- Both files sit next to `.env.prod` in the repository root and are ignored by git.

## Secrets

The server keeps one file, `.env.prod`, mode 600, owned by the deploy user. It is ignored by git (`.env.*` in `.gitignore`). Never commit it, never paste it in tickets or chat.

### Create it

From the repository root on the server:

```sh
deploy/init-env.sh --domain conriskexpert.com
```

[`deploy/init-env.sh`](../../deploy/init-env.sh):

- Generates `SESSION_SECRET`, `POSTGRES_PASSWORD`, `APP_DB_PASSWORD`, `S3_ACCESS_KEY`, `S3_SECRET_KEY` and `BACKUP_CIPHER_PASS`. It writes the database passwords into `DATABASE_URL` and `MIGRATE_DATABASE_URL` so they match.
- Asks for the values it cannot make (ACME e-mail, image registry and tag, Google, Brevo, off-site backup). Secret answers are read without echo.
- Takes answers ahead of time with flags (`--acme-email`, `--registry`, `--image-tag`) or `INIT_<KEY>` variables such as `INIT_SMTP_PASSWORD`. With `--non-interactive` the rest stays `CHANGEME`.
- Never prints a secret.
- Refuses to overwrite an existing `.env.prod`. `--force` replaces it and keeps the old file as `.env.prod.bak.<timestamp>` (mode 600). Delete the backup once the secrets are in the team secret store.

By hand instead: copy `deploy/compose/env.prod.example` to `.env.prod`, `chmod 600` it, and replace every `CHANGEME`. Use `openssl rand -hex 32` for `SESSION_SECRET` and `openssl rand -hex 24` for the database passwords and `BACKUP_CIPHER_PASS`. Then run `--check`.

### Value rules

`deploy/backup/deploy.sh` loads the env file by sourcing it in a shell, so a value must be plain: letters, digits and `. _ ~ : / @ % + , = ? -` only. `init-env.sh` rejects an answer with a space, quote, `$`, backtick, `;`, `&`, `|`, `<`, `>`, parentheses, backslash, CR or LF. It names the key, never the value. Secrets from Google and Brevo are normally plain; if one is not, regenerate it.

`deploy/init-env.sh --check` flags such a value in an existing file too, so a hand edit is caught before `pull` and `up`.

Database settings (such as `DATABASE_URL`) come from the same file. The example shows the shape.

### Check it

```sh
deploy/init-env.sh --check [file]
```

It lists every `CHANGEME` left and every broken rule: equal database passwords, a password that needs URL escaping, a `DATABASE_URL` that does not match `APP_DB_PASSWORD`, a short secret, a value the shell would change, a file mode other than 600 or 400. It prints key names only. It prints `<file> ok` when clean and exits 1 on a problem.

`deploy.sh` runs this check on the env file before `pull` and `up` with `compose.prod.yaml`, and stops on any problem. Compose then fails at start if a required variable is empty (`IMAGE_DIGEST_*`, which `deploy.sh pull` writes, `SESSION_SECRET`, `SMTP_*`, `GOOGLE_*`, `ACME_EMAIL`, `APP_DB_PASSWORD`).

### Change a secret

- Edit `.env.prod`, then run `deploy/backup/deploy.sh up -d`. Compose does not see a secret file's content change, so `deploy.sh` puts a short hash of each service's own secrets in its `cre.secrets-rev` label. A changed secret changes the label, and `up -d` recreates that service only. Plain `docker compose up -d` skips this: use `--force-recreate` there.
- Rotating `SESSION_SECRET` logs every user out.
- `SMTP_PASSWORD`, `GOOGLE_CLIENT_SECRET` and `BACKUP_S3_SECRET` rotate the same way. The full table is in [incident.md](incident.md#4-rotate-secrets).
- Keep a copy of every secret in the team secret store, with `BACKUP_CIPHER_PASS` kept off the server's own backup bucket.

## Where secrets live

There is no separate vault server. Secrets are in two places, both readable only by root on the server. Neither is in git or in an image.

| Store                                | What is in it                                                                                                                                                                                         | Who makes it                                                                                | Copy elsewhere                                                               |
| ------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| `.env.prod` (mode 600)               | `SESSION_SECRET`, the database passwords and URLs, `SMTP_PASSWORD`, `GOOGLE_CLIENT_SECRET`, the RustFS root key (`S3_ACCESS_KEY`, `S3_SECRET_KEY`), the off-site backup keys and `BACKUP_CIPHER_PASS` | `init-env.sh`, or the provider (Brevo, Google, the backup bucket)                           | Team secret store                                                            |
| The `keys` volume (`<project>_keys`) | The internal service credentials: the Valkey `api` and `worker` passwords, the Gotenberg password, and the RustFS `cre-app` and `cre-mirror` keys                                                     | The one-shot `keys` service ([`keys.sh`](../../deploy/compose/init/keys.sh)), on every `up` | None. Nobody needs them. If the volume is lost, the next `up` makes new ones |

How they reach the containers:

- **Never as environment variables.** Compose mounts each secret from `.env.prod` as a file in `/run/secrets/` (owned by the service's user, mode 0400). The api, worker and migrate read `NAME_FILE`. Postgres reads `POSTGRES_PASSWORD_FILE` and RustFS reads `RUSTFS_ACCESS_KEY_FILE`. `docker inspect` and `docker compose config` show no secret values in a container's configured environment. A start script may export its own secret to its own process (the Gotenberg one does), and the Go programs set the values they loaded, so a child process of those inherits them. Only someone who can already read the container's files can see them.
- **Only what each service needs.** `compose_test.sh` checks this list:

  | Service         | From `.env.prod`                                                       | From the `keys` volume (`/run/cre`)                                        |
  | --------------- | ---------------------------------------------------------------------- | -------------------------------------------------------------------------- |
  | api             | database URL (`cre_app`), session secret, SMTP password, Google secret | its Valkey password, the `cre-app` key                                     |
  | worker          | database URL (`cre_app`)                                               | its Valkey password, the `cre-app` key, the Gotenberg password             |
  | migrate         | owner database URL, `APP_DB_PASSWORD`                                  |                                                                            |
  | db              | `POSTGRES_PASSWORD`                                                    |                                                                            |
  | rustfs, s3-init | RustFS root key                                                        | s3-init: the `cre-app` and `cre-mirror` keys                               |
  | valkey          |                                                                        | the `api` and `worker` passwords (it stores only their SHA-256 in its ACL) |
  | gotenberg       |                                                                        | its password                                                               |
  | backup          | off-site keys, `BACKUP_CIPHER_PASS`                                    | the `cre-mirror` key (read-only)                                           |
  | web, caddy      |                                                                        |                                                                            |

- **One account per service.** Valkey has no anonymous user: the api and the worker sign in as `api` and `worker`, and `worker` can touch only the job queue (`asynq:*`). Gotenberg's render routes need its password. The api and worker use the RustFS user `cre-app`, which can only read, write and delete objects under `reports/` and `exports/` of the app bucket (and list only under those two prefixes). The root key stays with rustfs and `s3-init`. The mirror job reads `reports/` with `cre-mirror`.

Check, after a deploy:

```sh
deploy/backup/deploy.sh exec valkey valkey-cli ping          # NOAUTH: no anonymous access
deploy/backup/deploy.sh logs s3-init | tail -1               # users cre-app and cre-mirror set
docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' \
  "$(deploy/backup/deploy.sh ps -q api)" | grep -E '^(SESSION_SECRET|DATABASE_URL|SMTP_PASSWORD)='
```

The last command prints nothing.

## Internal TLS

Every connection between containers is TLS, not only the ones to the internet. The `keys` service makes a small certificate authority (CA) on the first `up` and a certificate for each server: `db`, `valkey`, `rustfs`, `gotenberg`, `api` and `web`. The CA can sign only those six DNS names (a name constraint that also excludes every IP address and allows no real e-mail or URI name), so its key could not vouch for any internet site or address. Clients check every certificate and its name; a plain connection is refused. The RustFS console on port 9001 is TLS too (checked on rustfs 1.0.6), and it is not published outside `private-net`.

| From                         | To        | How                                                            |
| ---------------------------- | --------- | -------------------------------------------------------------- |
| Caddy                        | web, api  | `reverse_proxy https://...` with `tls_trust_pool`              |
| web                          | api       | `https://api:4000`, `NODE_EXTRA_CA_CERTS`                      |
| api, worker, migrate         | db        | `PGSSLMODE=verify-full`; `pg_hba.conf` rejects TCP without TLS |
| api, worker                  | valkey    | `rediss://`, TLS port only                                     |
| api, worker, s3-init, backup | rustfs    | `https://rustfs:9000`                                          |
| worker                       | gotenberg | `https://gotenberg:3000`                                       |

What stays plain, and why: the Postgres Unix socket (no network), and the worker and backup metrics, which listen on `127.0.0.1` inside their own containers only.

- Certificates last 825 days, the CA 10 years. Each `up` re-issues a certificate that expires within 30 days and prints a warning 60 days before.
- A new certificate is loaded when its service restarts: `deploy/backup/deploy.sh restart`.
- If the CA key and certificate ever do not match (a crash while the CA was replaced), the next `up` makes a new CA and new certificates.
- To replace the CA and every certificate (for example if the `keys` volume may have been read):

  ```sh
  deploy/backup/deploy.sh run --rm keys rotate-tls
  deploy/backup/deploy.sh up -d
  deploy/backup/deploy.sh restart
  ```

- `DATABASE_URL` and `MIGRATE_DATABASE_URL` carry no `?sslmode=`: compose sets `verify-full`. `init-env.sh --check` refuses a URL with another mode.

Check, after a deploy:

```sh
deploy/backup/deploy.sh exec db psql -U cre_owner -d cre -c \
  "SELECT usename, ssl FROM pg_stat_ssl JOIN pg_stat_activity USING (pid) WHERE datname = 'cre'"
deploy/backup/deploy.sh logs keys | tail -2
```

Every `cre_app` row shows `ssl` = `t`, and `keys` prints no warning.

## Rotate the internal credentials

Do this once a year, or at once if the `keys` volume may have been read.

1. Make new passwords and secrets.

   ```sh
   deploy/backup/deploy.sh run --rm keys rotate
   ```

2. Apply them. `up` runs `s3-init`, which gives the RustFS users `cre-app` and `cre-mirror` their new secrets.

   ```sh
   deploy/backup/deploy.sh up -d
   ```

3. Load the new passwords. With backup on, add `backup`.

   ```sh
   deploy/backup/deploy.sh restart valkey gotenberg api worker
   ```

Check: `deploy/backup/deploy.sh ps` shows every service healthy, and a new report finishes.

- The old S3 secrets stop working at once. Report jobs and S3 calls fail for the few seconds between `up` and the restart.
- The RustFS access keys (the user names) do not change, so no old user is left behind. `s3-init` also removes any other RustFS user it finds, so a user made by hand (a console user for debugging, say) is gone after the first `up -d`.
- The secrets in `.env.prod` rotate with the table in [incident.md](incident.md#4-rotate-secrets).

## Database roles

Two roles, two connection strings:

| Role                                                  | Used by         | Variable               | Rights                                                                          |
| ----------------------------------------------------- | --------------- | ---------------------- | ------------------------------------------------------------------------------- |
| `cre_owner` (`POSTGRES_USER`, superuser in the image) | `migrate` only  | `MIGRATE_DATABASE_URL` | owns the schema                                                                 |
| `cre_app`                                             | `api`, `worker` | `DATABASE_URL`         | SELECT, INSERT, UPDATE, DELETE on tables; only SELECT and INSERT on `audit_log` |

- The migration creates `cre_app` without a password. Every start of `migrate` (after `up`) runs `ALTER ROLE cre_app WITH LOGIN PASSWORD ...` with the value of `APP_DB_PASSWORD`, so the password never sits in a migration or in the image.
- `init-env.sh` generates it (`openssl rand -hex 24`) and puts it in `.env.prod` twice: as `APP_DB_PASSWORD` and inside `DATABASE_URL` (`postgres://cre_app:<password>@db:5432/cre`). By hand, use the same command. A hex value needs no URL escaping. Keep it different from `POSTGRES_PASSWORD`; `--check` tests both.
- At startup, `api` and `worker` check which role they connect as. If it is a superuser, owns `audit_log` or can UPDATE it (for example an old `.env.prod` with `cre_owner` in `DATABASE_URL`), they log a warning that names the role and says to use `cre_app`. With `DB_REQUIRE_APP_ROLE=true` (set in `env.prod.example`) they refuse to start instead. It is off by default, including in the local `.env.example`, so an old local setup still starts. Compose passes it to both services.
- To rotate the password, change both values and redeploy: `migrate` sets the new password, then `api` and `worker` restart with the new `DATABASE_URL`.

Check, after the first deploy:

```sh
deploy/backup/deploy.sh exec db psql -U cre_owner -d cre -c "SELECT usename FROM pg_stat_activity WHERE datname = 'cre'"
deploy/backup/deploy.sh exec db psql -U cre_owner -d cre -c "SET ROLE cre_app; DELETE FROM audit_log"
```

The first lists `cre_app` for the api and worker connections. The second answers `permission denied`.

## Clock

Containers use the host clock. Session expiry, one-time code lifetimes, the check of Google ID tokens (`exp` and `iat`, with only 60 s of skew allowed), backup schedules and the times in the audit log all depend on it, so the host must sync with NTP.

- Turn on time sync: `sudo timedatectl set-ntp true` (systemd-timesyncd), or install `chrony` if the provider recommends it.
- Leave the host time zone as it is: the database stores `timestamptz` in UTC, and backup times use `Asia/Bangkok` explicitly.

Check: `timedatectl` shows `System clock synchronized: yes` and `NTP service: active`.

## DNS and TLS

Two modes, chosen by `EDGE_PROXY` in `.env.prod` (optional, default `none`). The mode changes who sits in front of Caddy and where its certificate comes from. The security headers, the plain-HTTP rules (the api answers 403, pages redirect) and the TRACE block are the same in both.

| `EDGE_PROXY`     | Who reaches Caddy                                                        | Certificate                                                               | Client address                                                       |
| ---------------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| `none` (default) | Visitors, directly. Any DNS provider, or Cloudflare with the grey cloud  | Let's Encrypt, by Caddy itself (`ACME_EMAIL`)                             | The TCP peer. A client `X-Forwarded-For` is ignored                  |
| `cloudflare`     | Only Cloudflare (Authenticated Origin Pulls), site behind the orange cloud | A Cloudflare Origin CA certificate you make by hand, in files on the host | `CF-Connecting-IP`, believed only from Cloudflare's published ranges |

### Mode none

1. Add an `A` record for `conriskexpert.com` pointing to the server. Add an `AAAA` record only after [IPv6 is enabled](deploy.md#enable-ipv6-optional); before that, IPv6 visitors show Docker's gateway address. With Cloudflare as the DNS provider, keep the record grey (DNS only).
2. Open ports 80 and 443 to the internet. Nothing else is published.
3. Caddy gets a Let's Encrypt certificate on first start (`ACME_EMAIL` in `.env.prod`). The `caddy-data` volume keeps it; do not delete the volume.

Check: `dig +short conriskexpert.com` prints the server address.

### Mode cloudflare

Use it when the site sits behind the Cloudflare proxy (the free plan is enough). Visitors reach Cloudflare, which connects to this server over HTTPS. There is no Caddy plugin and no Cloudflare API token on the server.

In the Cloudflare dashboard, for the domain:

1. SSL/TLS > Overview: set the encryption mode to **Full (strict)**, so Cloudflare checks the origin certificate. Never use Flexible: Cloudflare would connect over plain HTTP, and the api answers 403 there.
2. SSL/TLS > Origin Server > Create Certificate: let Cloudflare generate the private key (RSA or ECC), list `conriskexpert.com` and `*.conriskexpert.com`, choose 15 years. Copy the certificate and the private key; the key is shown only once.
3. SSL/TLS > Origin Server > Authenticated Origin Pulls: turn it on. Cloudflare then presents a client certificate to the origin, and Caddy accepts nothing else.
4. DNS: the `A` record points to this server's public address with the orange cloud (Proxied). The name then resolves to Cloudflare, not to this server. Keep the `AAAA` record out until [IPv6 is enabled](deploy.md#enable-ipv6-optional).

On the server, in the repository root:

```sh
mkdir -p .cloudflare && chmod 700 .cloudflare
cat > .cloudflare/origin.pem   # paste the certificate, then Ctrl-D
cat > .cloudflare/origin.key   # paste the private key, then Ctrl-D
chmod 600 .cloudflare/origin.key
```

Then set `EDGE_PROXY=cloudflare` in `.env.prod` (`deploy/init-env.sh --edge-proxy cloudflare` writes it into a new file) and run `deploy/init-env.sh --check`. With this mode it also looks at both files: they exist, the key is mode 600 or 400, the key belongs to the certificate, the certificate has not expired and it covers `SITE_ADDRESS`.

`deploy/backup/deploy.sh` then adds [`compose.cloudflare.yaml`](../../deploy/compose/compose.cloudflare.yaml). It swaps Caddy's Caddyfile for [`Caddyfile.cloudflare`](../../deploy/compose/Caddyfile.cloudflare) and mounts these files:

| File                                                                                  | Where it comes from                                                              |
| ------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- |
| `origin.pem` and `origin.key` in `CLOUDFLARE_ORIGIN_DIR` (default `.cloudflare/`)     | Made by hand in step 2. Ignored by git; never in an image, a volume or the environment |
| [`cloudflare-origin-pull-ca.pem`](../../deploy/compose/cloudflare-origin-pull-ca.pem) | Cloudflare's public CA for the origin-pull client certificate, committed         |
| [`cloudflare-ips.caddy`](../../deploy/compose/cloudflare-ips.caddy)                   | Cloudflare's published IP ranges, committed                                      |

Good to know:

- Only Cloudflare trusts an Origin CA certificate. A browser that reaches the server directly would see an untrusted certificate, and Authenticated Origin Pulls refuses the connection first.
- The origin-pull certificate Cloudflare presents is the same for every Cloudflare customer: it proves "this is Cloudflare", not "this is my zone". Another customer's zone could point at your IP and pass the handshake. That is why the client address still depends on the IP ranges, and why Caddy takes it from `CF-Connecting-IP`, which Cloudflare sets to the caller's real address.
- Cloudflare's ranges change rarely. Before each release run `deploy/cloudflare-ips.sh --check` (it needs the network, so it is not part of CI). If it exits 1, run `deploy/cloudflare-ips.sh`, read the diff and commit [`cloudflare-ips.caddy`](../../deploy/compose/cloudflare-ips.caddy). A range that is missing means visitors behind it show a Cloudflare address.
- The origin-pull CA expires on 2029-11-01 (`deploy/test/caddyfile_test.sh` fails once it has). Replace the file from <https://developers.cloudflare.com/ssl/static/authenticated_origin_pull_ca.pem> and update the fingerprint in that test.
- A per-zone origin-pull certificate (one you upload to Cloudflare for this zone) is stricter and only needs a different CA file here. It is not set up.

Check, after `deploy/backup/deploy.sh up -d`:

```sh
curl -sI https://conriskexpert.com/api/v1/healthz                                  # through Cloudflare: 200
curl -skI --resolve conriskexpert.com:443:<server-ip> https://conriskexpert.com/   # direct to the server: fails
```

The second command must fail at the TLS handshake (`certificate required`). Then sign in and open `/account/devices`: the current device shows your network, not a Cloudflare or Docker address.

### Switch modes

Only Cloudflare trusts an Origin CA certificate, so the order matters. Each switch has a short window of failures; do the steps one after another.

None to cloudflare (the mode first, the orange cloud last):

1. In the dashboard, make the Origin CA certificate, set Full (strict) and turn on Authenticated Origin Pulls. While the record is grey, these change nothing for visitors. Put `origin.pem` and `origin.key` on the server.
2. Set `EDGE_PROXY=cloudflare` in `.env.prod`, run `deploy/init-env.sh --check` and `deploy/backup/deploy.sh up -d`. Visitors who still reach the server directly now fail, so go straight to step 3.
3. Turn the record orange. Visitors whose resolver still has the old address fail until its TTL ends (5 minutes with the default).

Cloudflare to none (the orange cloud last, again):

1. Set `EDGE_PROXY=none` (or remove the line) and run `deploy/backup/deploy.sh up -d`. Caddy asks Let's Encrypt for a certificate and stops asking for a client certificate. Cloudflare's Full (strict) accepts a Let's Encrypt certificate, so proxied visitors keep working. Visitors show a Cloudflare address in sessions and audit rows from now until step 2, so keep the window short.
2. Turn the record grey (DNS only). Check `deploy/backup/deploy.sh logs caddy | grep -i "certificate obtained"`. If Let's Encrypt could not reach the server through the proxy, it succeeds once the record is grey; run `deploy/backup/deploy.sh restart caddy` if it does not retry.
3. Delete the Origin CA certificate in the dashboard when you will not go back.

Never turn the cloud grey while `EDGE_PROXY=cloudflare` is set (browsers get a certificate they do not trust and Caddy demands a client certificate). Never leave `EDGE_PROXY=none` behind the orange cloud for longer than the switch: every visitor then shows a Cloudflare address, so rate limits count Cloudflare, not visitors.

## Client address and private-net

The api records the visitor's network in each session (the devices page) and the visitor's address in each audit row, and rate limits by it. It reads the address from `X-Forwarded-For` only when the request comes from `TRUSTED_PROXIES`. Compose sets that to Caddy's fixed address on `private-net` (`CADDY_PRIVATE_IP`, default `172.30.0.2`) as a single `/32`, so no other container (web, for one) can forge a client address. Caddy replaces any `X-Forwarded-For` the visitor sent.

Behind the Cloudflare proxy ([mode cloudflare](#mode-cloudflare)) the chain is one hop longer, and the api side stays the same:

1. The visitor connects to Cloudflare. Cloudflare connects to Caddy and sets `CF-Connecting-IP` to the visitor's address (and appends it to `X-Forwarded-For`).
2. [`Caddyfile.cloudflare`](../../deploy/compose/Caddyfile.cloudflare) sets `trusted_proxies static` to Cloudflare's published ranges and nothing else (never `private_ranges`, never `0.0.0.0/0`), and `client_ip_headers CF-Connecting-IP`. When the TCP peer is inside a range, Caddy takes the client address from that header. For any other peer it ignores `CF-Connecting-IP` and `X-Forwarded-For` and uses the peer's own address.
3. Every `reverse_proxy` then sets `X-Forwarded-For` to exactly that address (`header_up X-Forwarded-For {client_ip}`). Without it Caddy would pass on `visitor, cloudflare-edge`, and the api, which reads the last entry, would take the Cloudflare address for the visitor.
4. The api trusts only Caddy's address (`TRUSTED_PROXIES`), reads that one entry and gets the visitor. Sessions, audit rows, rate limits and logs work as without Cloudflare.

If a request ever arrives from Cloudflare without `CF-Connecting-IP`, the client address is the Cloudflare edge address. [`deploy/test/cloudflare_edge_test.sh`](../../deploy/test/cloudflare_edge_test.sh) runs the real Caddyfile and checks the chain, including that a forged header from a non-Cloudflare peer never reaches the api. `deploy/backup/deploy.sh config | grep Caddyfile` shows which mode a host runs.

For this, `private-net` has a fixed subnet (`PRIVATE_NET_SUBNET`, default `172.30.0.0/24`). Other containers take addresses only from `PRIVATE_NET_RANGE` (default `172.30.0.128/25`), so Caddy's address is free whatever order they start in.

Notes for the upgrade that brings this in (#359):

- `up -d` recreates `private-net`, because its subnet is now fixed, and the containers on it. Expect a short outage. If your Compose refuses to remove the network ("active endpoints"), run `deploy/backup/deploy.sh down` once, then `deploy/backup/deploy.sh up -d`. Never run `down -v`: it deletes the volumes (database, certificates, uploads).
- Sessions and `audit_log` rows written before keep the Docker address. Nothing rewrites them. New sign-ins are right.
- Keep the defaults unless `172.30.0.0/24` clashes with a network on the host or its VPN. Then set `PRIVATE_NET_SUBNET`, `PRIVATE_NET_RANGE` and `CADDY_PRIVATE_IP` together in `.env.prod`: the range inside the subnet, Caddy's address inside the subnet and outside the range. `TRUSTED_PROXIES` follows `CADDY_PRIVATE_IP`; do not set it by hand. Changing them later recreates the network the same way.
- Check after the deploy:

  ```sh
  deploy/backup/deploy.sh logs api | grep "TRUSTED_PROXIES is empty"
  ```

  It must print nothing. Then sign in and open `/account/devices`: the current device shows your network, not `172.x`. If not, see [the devices page shows a Docker address](deploy.md#the-devices-page-shows-a-docker-address).

## IPv6 on public-net

`public-net` is the one network Caddy publishes ports on. The deploy turns IPv6 on there only when `PUBLIC_NET_IPV6=true` is in `.env.prod`: `deploy.sh` then adds [`compose.ipv6.yaml`](../../deploy/compose/compose.ipv6.yaml), which sets `enable_ipv6` and a ULA subnet (`PUBLIC_NET_SUBNET6`, default `fd00:c4e:1::/64`, private and never routed). `private-net` has IPv4 only, so the two cannot overlap.

Why the gateway shows up without it. Docker publishes `[::]:443` too. With no IPv6 on the network, the userland proxy (`docker-proxy`) accepts the IPv6 connection and opens a new IPv4 one to Caddy, so Caddy sees the network's gateway as the client. The same happens to any connection that goes through the proxy. With IPv6 on the network, `"ip6tables": true` and `"userland-proxy": false`, the kernel forwards the packets and Caddy sees the real address. `ipv6` and `fixed-cidr-v6` in `daemon.json` change only Docker's default bridge, not compose networks.

Why it is opt-in and not in `compose.yaml`:

- Without the two daemon settings it gives no benefit.
- On a host whose kernel has IPv6 off (`ipv6.disable=1`), Docker can refuse to create a network with IPv6, and the whole stack would not start. A host that does not serve IPv6 should not meet that.
- Turning it on or off recreates `public-net` and Caddy (a few seconds). Compose does it on `up -d`.

Checked on Docker 29.8 with Compose 5.5: a network with `enable_ipv6` and an IPv6 subnet is created on a host whose daemon has no IPv6 settings, Docker adds the IPv4 subnet itself, and a published port listens on `0.0.0.0` and `[::]`. The Docker docs show `enable_ipv6` on a user-defined network without any `daemon.json` change. The real client address of a remote IPv6 visitor needs a host with IPv6 and the two daemon settings, and is checked by step 6 of [Enable IPv6](deploy.md#enable-ipv6-optional).

From the server itself, `curl` to the published port (`[::1]` or the host's own address) goes through the proxy or loopback and shows a local address. Test from another machine.

## Brevo (OTP e-mail)

1. In Brevo, add and verify the sending domain `conriskexpert.com`.
2. Publish the DNS records Brevo shows:
   - SPF: one TXT at the apex that includes Brevo, for example `v=spf1 include:spf.brevo.com ~all` (merge with any existing SPF).
   - DKIM: the `brevo1._domainkey` and `brevo2._domainkey` records Brevo gives.
   - DMARC: TXT `_dmarc` such as `v=DMARC1; p=none; rua=mailto:<ops mailbox>`. Move to `quarantine` once reports are clean.
   - Brevo's `brevo-code` TXT verification record.
3. Create an SMTP key (SMTP & API, SMTP tab). `SMTP_USER` is the SMTP login shown there, `SMTP_PASSWORD` is the key.
4. Defaults in `compose.prod.yaml`: `smtp-relay.brevo.com`, port 587 (STARTTLS), `SMTP_FROM=no-reply@conriskexpert.com`. Only `api` has outbound access (`egress-net`). In production the api refuses to send when the relay does not offer STARTTLS (`SMTP_REQUIRE_TLS` defaults to true; leave it unset).

Check: Brevo shows the domain as verified.

## Google sign-in

Without `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` the api still starts, and `/api/v1/auth/google/*` answers 503 `google_unavailable`. Production requires both (`compose.prod.yaml`).

1. In Google Cloud Console open APIs & Services, OAuth consent screen, and configure it (External, scopes `openid` and `email`; the api asks for no others).
2. Credentials, Create credentials, OAuth client ID, type Web application.
3. Authorized redirect URI: `PUBLIC_BASE_URL` + `/api/v1/auth/google/callback`, for example `https://conriskexpert.com/api/v1/auth/google/callback`.
4. Authorized JavaScript origin: the value of `PUBLIC_BASE_URL` (`https://conriskexpert.com`).
5. Put the client id and secret in `.env.prod` as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`. `PUBLIC_BASE_URL` must be set (it already is). Set `GOOGLE_REDIRECT_URL` only if the registered callback differs from the default above.
6. Redeploy the api and open the log-in page.

Check: the Google button takes you to `accounts.google.com`. The api's `POST /auth/google/start` (CSRF token plus body `{"intent":"login"}`) answers 200 with an `authorization_url` on `accounts.google.com` instead of 503.

Optional limits: `RL_GOOGLE_IP_LIMIT` and `_WINDOW` (default 30 per 15m per IP), `RL_REPORT_REQUEST_LIMIT` and `_WINDOW` (default 10 per 10m per account).

## Logs

Production containers log to the host's systemd journal (`compose.prod.yaml`, driver `journald`, tag `cre.<container>`). A log stays when its container is recreated, and `deploy/backup/deploy.sh logs` still reads it.

### Keep it on disk (once per host)

```sh
sudo deploy/logs/setup.sh journald --retention-days 90 --max-size 2G
```

The journal is readable by root and the groups journald gives access to: `systemd-journal`, and also `adm` on Debian and Ubuntu or `wheel` on RHEL, so check who is in them. The logs hold client IP addresses: choose the retention with the project owner (90 days is the default). `--dry-run` prints the files and changes nothing.

Check: `journalctl -o cat CONTAINER_TAG=cre.cre-api-1 -n 3` prints recent api lines.

### Ship them off the host (optional)

Off until you run it, because it needs a second machine or a log service that accepts syslog over TLS (ASVS V16.4.3). On the log host, set up rsyslog from [`deploy/logs/receiver.conf.example`](../../deploy/logs/receiver.conf.example). Then on the app host:

```sh
sudo apt-get install rsyslog rsyslog-gnutls
sudo deploy/logs/setup.sh forward --host logs.example.net --ca /etc/cre/log-ca.crt
```

rsyslog reads the journal, keeps only the `cre.*` lines, and sends them over TLS (port 6514, the log host's certificate and name checked). A disk queue of up to 1 GB holds the lines while the log host is down, so a restart of either side loses nothing. `--dry-run` prints the file first. `forward-off` stops it. If the host's `/etc/rsyslog.conf` already loads `imjournal` (RHEL family), remove that line from the generated file.

Check: on the log host, `/var/log/cre/<app host>/<today>.log` grows when you open the site.

## PDF timeout settings

Set these in `.env.prod`. The fix steps by symptom are in [Gotenberg or PDF reports fail](deploy.md#gotenberg-or-pdf-reports-fail).

| Variable                           | Default | What it limits                                                                                                                                                                                                                                                                                           |
| ---------------------------------- | ------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GOTENBERG_CHROMIUM_START_TIMEOUT` | `90s`   | How long Chromium may take to start, at boot and after every 100 renders (Gotenberg's own default is 20s).                                                                                                                                                                                               |
| `GOTENBERG_API_START_TIMEOUT`      | `120s`  | How long Gotenberg waits for Chromium before its API starts (its own default is 30s). Keep it above the Chromium value, or Gotenberg exits at boot with `[FATAL] starting api: waiting for modules readiness`. At most `270s`: the health check allows a 150 s start period and then 5 tries 30 s apart. |
| `GOTENBERG_API_TIMEOUT`            | `90s`   | How long Gotenberg lets one render run (its own default is 30s). The start script refuses a value that is not a positive duration such as `90s` or `2m`, and the container stops with that message.                                                                                                      |
| `PDF_TIMEOUT`                      | `120s`  | How long the worker waits for one try. It must be longer than Gotenberg's limit so Gotenberg answers first, with a clear error. A report is tried twice, so two tries plus the half-second pause must fit in `REPORT_TIMEOUT`. The worker refuses to start otherwise and names the two variables.        |
| `REPORT_TIMEOUT`                   | `5m`    | The limit for the whole report job. It must stay under 30m. The stuck-job sweep waits this long plus `JOB_STUCK_MARGIN` (10m), so raising it only delays the sweep.                                                                                                                                      |

Order to keep:

```text
GOTENBERG_API_TIMEOUT  <  PDF_TIMEOUT,   PDF_TIMEOUT * 2 + 1s  <=  REPORT_TIMEOUT  <  30m
GOTENBERG_CHROMIUM_START_TIMEOUT  <  GOTENBERG_API_START_TIMEOUT  <=  270s
```

Recreate both services after a change: `deploy/backup/deploy.sh up -d gotenberg worker`.

## New settings between versions

A version can add settings to `deploy/compose/env.prod.example`. Before it changes anything, [`upgrade.sh`](../../deploy/upgrade.sh) compares that file of the target version with `.env.prod`. Only plain `KEY=value` and `# KEY=value` lines count. Comment prose is ignored, and `init-env.sh --check` refuses `export KEY=` lines.

| Kind           | What it is                                                                                                           | What the upgrade does                                                                                                                                                                                                                                                                                                   |
| -------------- | -------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Required       | An active `KEY=` line in the example, with no active line in `.env.prod`. A commented `# KEY=` there does not count. | Stops with exit 2 and lists each key with its comments from the example.                                                                                                                                                                                                                                                |
| Optional       | A commented `# KEY=` placeholder in the example, in neither form in `.env.prod`.                                     | Never blocks. Prints "new optional settings in this version" and appends them, still commented and with their comments, under `# added by upgrade.sh v1.4.0 on <date> (optional; defaults apply)`. While commented, the compose default applies. Uncomment a line to change it and run `deploy/backup/deploy.sh up -d`. |
| No longer used | An active key in `.env.prod` that the example does not list. A key you added on purpose shows up here too.           | Reported, never deleted.                                                                                                                                                                                                                                                                                                |

Fix required settings, either way:

1. By hand: add each key to `.env.prod`.
2. Or let the script append them:

   ```sh
   deploy/upgrade.sh --add-missing v1.4.0
   ```

   It appends them under `# added by upgrade.sh v1.4.0 on <date>` with the example value, then stops. A value of the form `CHANGEME-openssl-rand-hex-<n>` is generated as `init-env.sh` does (`openssl rand -hex <n>`); any other `CHANGEME` is left for you. With nothing required missing it says so and exits 0 without upgrading.

3. Replace every `CHANGEME`, check, then run the upgrade again:

   ```sh
   bash deploy/init-env.sh --check .env.prod
   ```

Existing lines are never changed, except `IMAGE_TAG`. Before the first write, `.env.prod` is copied to `.env.prod.bak.<UTC timestamp>.<pid>` (mode kept). The file is written in place, so its mode (600) stays, and an appended block always starts on a new line. `--dry-run` shows the same report and changes nothing.

The `.env.prod.bak.*` copies hold every secret. After a good pull, `upgrade.sh` keeps the newest 5 and deletes the older ones (`UPGRADE_KEEP_BACKUPS`, a whole number from 1; anything else means 5). Delete the rest by hand once the upgrade is verified and the team secret store is up to date.

## What upgrade.sh does, by hand

Use these steps when the script cannot run, or to see where it stopped. Each step has a check; do not go on if it fails. Run them on the server, from the repository root.

`upgrade.sh` first refuses a checkout with local changes, runs `git fetch --tags`, checks that the tag and its four images exist, and compares the settings ([above](#new-settings-between-versions)). By hand, export the production files first. `deploy.sh` also falls back to `.env.prod` with a notice when there is no `.env`.

```sh
export ENV_FILE=.env.prod COMPOSE_EXTRA=compose.prod.yaml
```

1. Back up `.env.prod` and the pins.

   ```sh
   cp -p .env.prod .env.prod.bak.$(date -u +%Y%m%d%H%M%S)
   cp -p .env.digests .env.digests.before
   ```

   Check: both copies exist. If anything fails before step 5, copy both back and check out the previous version: the old containers still run.

2. Match the checkout. The compose files must come from the same commit as the images.

   ```sh
   git fetch origin --tags && git checkout v1.4.0
   ```

   Check: `git describe --tags --exact-match` prints the version (for a SHA, `git rev-parse HEAD` prints it).

3. Set the tag: edit the line `IMAGE_TAG=v1.4.0` in `.env.prod`.

   Check: `grep ^IMAGE_TAG .env.prod` shows it, and `bash deploy/init-env.sh --check .env.prod` prints `ok`.

4. Pin and pull the images. The wrapper reads `ENV_FILE`, maps `BACKUP_ENABLED` to the `backup` profile, runs preflight, builds the backup image and adds each file in `COMPOSE_EXTRA` (space or comma separated; relative names resolve in `deploy/compose`) after `compose.yaml` and `compose.backup.yaml`. With `compose.prod.yaml`, `pull` first runs `init-env.sh --check`, then resolves `IMAGE_TAG` to the four digests and writes them to `.env.digests`.

   ```sh
   deploy/backup/deploy.sh pull --ignore-buildable
   ```

   With backup on, `db` runs the backup image `cre-pgbackrest:local` that the wrapper just built. No registry has it, so the wrapper sets `DB_PULL_POLICY=never` and `pull` skips it.

   Check: the output lists `IMAGE_DIGEST_API`, `_WORKER`, `_MIGRATE` and `_WEB`, and the four `cre-*` images show `Pulled`. Errors: see [Troubleshooting](deploy.md#upgradesh-stops).

   `pull` writes `.env.digests` before the images download, so a pull that fails halfway leaves the new pin there: put the copy from step 1 back. After a good pull, `upgrade.sh` writes the version that ran before (the last `tag=` in `.env.digests.log`) to `.env.upgrade` (`UPGRADE_PREVIOUS`) for `--rollback`.

5. Start. The `migrate` service runs to completion before `api` and `worker` start. `up` makes the internal credentials first, runs the digests in `.env.digests`, and refuses to start if they were pinned for another `IMAGE_TAG` (run step 4 again).

   ```sh
   deploy/backup/deploy.sh up -d
   ```

   Check: `deploy/backup/deploy.sh ps -a` lists every service healthy, the one-shot jobs `keys`, `s3-init` and `migrate` exited with 0, and no `mailpit`. If `s3-init` or `migrate` failed, read `deploy/backup/deploy.sh logs <service>` and do not go on. (`upgrade.sh` polls this until it holds, up to `--timeout`.)

6. Check health. (`upgrade.sh` uses `PUBLIC_BASE_URL` from `.env.prod`.)

   ```sh
   curl -fsS https://conriskexpert.com/api/v1/healthz
   ```

   Check: HTTP 200. On failure, [roll back](deploy.md#roll-back).

7. Confirm the digest that runs. (`upgrade.sh` prints the pinned digests.)

   ```sh
   tail -1 .env.digests.log
   docker inspect --format '{{.Config.Image}} {{index .Config.Labels "org.opencontainers.image.revision"}}' <container>
   ```

   Check: the log line shows the version and four digests, and each container's image is `...@sha256:` with the digest from that line. The revision label is the commit the version points to.

## Staging acceptance checklist

- [ ] Real OTP delivered through Brevo
- [ ] Google sign-in completes
- [ ] First full backup in the S3-compatible bucket, restore check passes
- [ ] Running images match the digests pinned for the intended version or SHA
- [ ] `timedatectl` on the host shows `System clock synchronized: yes`
- [ ] `journalctl CONTAINER_TAG=cre.cre-api-1 -n 1` shows an api line, and the journal is persistent
