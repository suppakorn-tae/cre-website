# Deploy runbook: production (conriskexpert.com)

Spec: Architecture v2.3 with decisions v2.16 (Stack, Networking, Backup and
recovery, Kubernetes-readiness 1 and 6; v2.13 fixed the domain, Brevo and the
S3-compatible backup repository).
Files: `deploy/compose/compose.prod.yaml`, `deploy/compose/Caddyfile.prod`,
`deploy/compose/env.prod.example`, `.github/workflows/release.yml`.
Running on your own machine instead? See [dev.md](dev.md).

## How a deploy flows

Images are built by CI and pulled by the server. Production never builds on the server.
A person starts every deploy; nothing deploys by itself.

```mermaid
flowchart TD
    push["Push to main"] --> rel["release.yml"]
    rel --> img["4 images in GHCR<br/>cre-api, cre-worker, cre-migrate, cre-web<br/>tag = full commit SHA"]
    img --> stg["Staging: deploy by SHA"]
    stg --> vtag["Cut a release:<br/>push tag v1.4.0 on that commit"]
    vtag --> rel2["release.yml adds tag v1.4.0<br/>to the same digest<br/>and creates the GitHub release"]
    rel2 --> tag["On the server:<br/>deploy/upgrade.sh v1.4.0<br/>checks out the tag, sets IMAGE_TAG"]
    tag --> pull["deploy.sh pull<br/>resolves the tag to digests,<br/>records them, pulls"]
    pull --> up["deploy.sh up -d<br/>runs image@sha256:...,<br/>logs the deploy"]
    up --> mig["migrate runs to completion"]
    mig --> svc["api, worker and web start"]
    svc --> hc{"Health check<br/>/api/v1/healthz"}
    hc -- "ok" --> done(["Verify, then done"])
    hc -- "fails" --> rb["Roll back to the previous version"]
```

Images: `ghcr.io/<owner>/<repo>/cre-api`, `cre-worker`, `cre-migrate`, `cre-web`.
`IMAGE_REGISTRY` is `ghcr.io/<owner>/<repo>`.

- Every push to `main` builds all four, tagged by the full commit SHA.
- A release is a SemVer git tag (`v1.4.0`). Its run adds the version tag
  to the images of that commit, so the version and the SHA name the same
  digest (if the commit has no images yet, one build pushes both tags).
  It also creates a GitHub release with notes generated from the merged
  PRs since the previous tag.
- Production deploys a version; staging may deploy a SHA. `IMAGE_TAG`
  takes either. `deploy.sh` refuses `latest`, branch names and short SHAs.
- A tag in GHCR can be moved; a digest cannot. `deploy.sh pull` resolves
  `IMAGE_TAG` to each image's digest and writes them to `.env.digests`;
  compose runs `image@sha256:...` from that file, so what runs never
  changes behind your back. `deploy.sh up` appends each deploy (time, tag,
  commit, four digests) to `.env.digests.log`. Both files sit next to
  `.env.prod` in the repository root and are ignored by git.
- The first version is `v1.0.0`, cut when production first goes live.

## One-time setup

Tick each item. Do them in this order.

- [ ] **1. Server.** A Linux host with Docker Engine 28 or newer and Compose 2.32 or newer (the stack mounts volume subpaths and hands each service its secret files with their owner; Engine 27.4 with Compose 2.31 fails there). `deploy.sh up` and `make up` check this first, a deploy user in the `docker` group, and a clone of this repository. Open ports 80 and 443 to the internet; nothing else is published. Keep the clock in sync (see [Clock](#clock)).
- [ ] **2. GHCR login.** If the packages are private, log in once with a read-only token: `docker login ghcr.io`.
- [ ] **3. DNS and TLS.** See [DNS and TLS](#dns-and-tls).
- [ ] **4. Brevo.** See [Brevo](#brevo-otp-e-mail).
- [ ] **5. Google sign-in.** See [Google sign-in](#google-sign-in).
- [ ] **6. `.env.prod`.** Run `deploy/init-env.sh`. See [Secrets](#secrets).
- [ ] **7. Database roles.** `init-env.sh` sets `APP_DB_PASSWORD` in both places. See [Database roles](#database-roles).
- [ ] **8. Backups.** See [Backup](#backup).
- [ ] **8b. Logs.** Keep the journal on disk: `sudo deploy/logs/setup.sh journald`. Shipping to a separate log host is optional for now; see [Logs](#logs).
- [ ] **9. First deploy** with [Every deploy](#every-deploy), then the [staging acceptance checklist](#staging-acceptance-checklist-io-80).

### Clock

Containers use the host clock. Session expiry, one-time code lifetimes, the
check of Google ID tokens (`exp` and `iat`, with only 60 s of skew allowed),
backup schedules and the times in the audit log all depend on it, so the
host must sync with NTP.

- Turn on time sync: `sudo timedatectl set-ntp true` (systemd-timesyncd), or
  install `chrony` if the provider recommends it.
- Leave the host time zone as it is: the database stores `timestamptz` in UTC,
  and backup times use `Asia/Bangkok` explicitly.

Check: `timedatectl` shows `System clock synchronized: yes` and
`NTP service: active`.

### Secrets

- The server keeps one file, `.env.prod`, mode 600, owned by the deploy
  user. It is ignored by git (`.env.*` in `.gitignore`); never commit
  it, never paste it in tickets or chat.
- Create it with the script, from the repository root on the server:

  ```sh
  deploy/init-env.sh --domain conriskexpert.com
  ```

  It generates `SESSION_SECRET`, `POSTGRES_PASSWORD`, `APP_DB_PASSWORD`,
  `S3_ACCESS_KEY`, `S3_SECRET_KEY` and `BACKUP_CIPHER_PASS`, and writes the
  passwords into `DATABASE_URL` and `MIGRATE_DATABASE_URL` so they match. It
  asks for the values it cannot make (ACME e-mail, image registry and tag,
  Google, Brevo, off-site backup). Secret answers are read without echo.
  Give answers ahead of time with flags (`--acme-email`, `--registry`,
  `--image-tag`) or `INIT_<KEY>` variables such as `INIT_SMTP_PASSWORD`; with
  `--non-interactive` the rest stays `CHANGEME`. It never prints a secret.
- `deploy/backup/deploy.sh` loads the env file by sourcing it in a shell, so
  a value must be plain: letters, digits and `. _ ~ : / @ % + , = ? -` only.
  The script rejects any answer with a space, quote, `$`, backtick, `;`, `&`,
  `|`, `<`, `>`, parentheses, backslash, CR or LF (it names the key, never the
  value), and `--check` flags such values in an existing file. Secrets from
  Google and Brevo are normally plain; if one is not, regenerate it.
- It refuses to overwrite an existing `.env.prod`. `--force` replaces it and
  keeps the old file as `.env.prod.bak.<timestamp>` (mode 600); delete the
  backup once you have copied the secrets to the team secret store.
- `deploy/init-env.sh --check [file]` lists every `CHANGEME` left and every
  broken rule (equal database passwords, a password that needs URL escaping,
  a `DATABASE_URL` that does not match `APP_DB_PASSWORD`, a short secret, a
  value the shell would change, a file mode other than 600 or 400). It prints key names only and exits 1 if it finds
  a problem, so a deploy step can call it first.
- Manual fallback: copy `deploy/compose/env.prod.example` to `.env.prod`,
  `chmod 600` it, and replace every `CHANGEME` by hand, using
  `openssl rand -hex 32` for `SESSION_SECRET` and `openssl rand -hex 24` for
  the database passwords and `BACKUP_CIPHER_PASS`. Then run `--check`.
- A copy of every secret also lives in the team secret store, with
  `BACKUP_CIPHER_PASS` kept off the server's own backup bucket.
- Rotate `SMTP_PASSWORD`, `GOOGLE_CLIENT_SECRET`, `BACKUP_S3_SECRET` by
  editing `.env.prod` and re-running the deploy command. Rotating
  `SESSION_SECRET` logs every user out.
- `deploy.sh` runs `init-env.sh --check` on the env file before `pull` and
  `up` with `compose.prod.yaml` and stops on any problem (a leftover
  `CHANGEME`, a bad `IMAGE_TAG`, a short secret, a loose file mode). It also
  refuses an `IMAGE_TAG` that is not a release version or a full SHA.
  Compose then fails at start if a required variable is empty
  (`IMAGE_DIGEST_*`, which `deploy.sh pull` writes, `SESSION_SECRET`,
  `SMTP_*`, `GOOGLE_*`, `ACME_EMAIL`, `APP_DB_PASSWORD`).
- Database settings (such as `DATABASE_URL`) come from the same file; the
  example shows the shape.

Check: `deploy/init-env.sh --check` prints `.env.prod ok`.

#### Where secrets live

There is no separate vault server. Secrets are kept in two places, both
readable only by root on the server, and neither one is in git or in an
image:

| Store | What is in it | Who makes it | Copy elsewhere |
| --- | --- | --- | --- |
| `.env.prod` (mode 600) | `SESSION_SECRET`, the database passwords and URLs, `SMTP_PASSWORD`, `GOOGLE_CLIENT_SECRET`, the RustFS root key (`S3_ACCESS_KEY`, `S3_SECRET_KEY`), the off-site backup keys and `BACKUP_CIPHER_PASS` | `init-env.sh`, or the provider (Brevo, Google, the backup bucket) | Team secret store |
| The `keys` volume (`<project>_keys`) | The internal service credentials: the Valkey `api` and `worker` passwords, the Gotenberg password, and the RustFS `cre-app` and `cre-mirror` keys | The one-shot `keys` service, on the first `up` | None. Nobody needs them; if the volume is lost, the next `up` makes new ones |

How they reach the containers:

- **Never as environment variables.** Compose mounts each secret from
  `.env.prod` as a file in `/run/secrets/` (owned by the service's user,
  mode 0400). The api, worker and migrate read `NAME_FILE`; Postgres reads
  `POSTGRES_PASSWORD_FILE` and RustFS reads `RUSTFS_ACCESS_KEY_FILE`.
  `docker inspect` and `docker compose config` show no secret values in a
  container's configured environment. (A start script may export its own
  secret to its own process, as the Gotenberg one does, and the Go programs
  set the values they loaded, so a child process of those inherits them. Only
  someone who can already read the container's files can see them.)
- **Only what each service needs.** `compose_test.sh` checks this list:

  | Service | From `.env.prod` | From the `keys` volume (`/run/cre`) |
  | --- | --- | --- |
  | api | database URL (`cre_app`), session secret, SMTP password, Google secret | its Valkey password, the `cre-app` key |
  | worker | database URL (`cre_app`) | its Valkey password, the `cre-app` key, the Gotenberg password |
  | migrate | owner database URL, `APP_DB_PASSWORD` | |
  | db | `POSTGRES_PASSWORD` | |
  | rustfs, s3-init | RustFS root key | s3-init: the `cre-app` and `cre-mirror` keys |
  | valkey | | the `api` and `worker` passwords (it stores only their SHA-256 in its ACL) |
  | gotenberg | | its password |
  | backup | off-site keys, `BACKUP_CIPHER_PASS` | the `cre-mirror` key (read-only) |
  | web, caddy | | |

- **One account per service.** Valkey has no anonymous user: the api and the
  worker sign in as `api` and `worker`, and `worker` can touch only the job
  queue (`asynq:*`). Gotenberg's render routes need its password. The api and
  worker use the RustFS user `cre-app`, which can only read, write and delete
  objects under `reports/` and `exports/` of the app bucket (and list only
  under those two prefixes); the root key
  stays with rustfs and `s3-init`. The mirror job reads `reports/` with
  `cre-mirror`.

Check, after a deploy:

```sh
deploy/backup/deploy.sh exec valkey valkey-cli ping          # NOAUTH: no anonymous access
deploy/backup/deploy.sh logs s3-init | tail -1               # users cre-app and cre-mirror set
docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' \
  "$(deploy/backup/deploy.sh ps -q api)" | grep -E '^(SESSION_SECRET|DATABASE_URL|SMTP_PASSWORD)='
```

The last command prints nothing.

To change a secret in `.env.prod`, edit it and run `deploy/backup/deploy.sh up -d`.
Compose does not see a secret file's content change, so `deploy.sh` puts a
short hash of each service's own secrets in its `cre.secrets-rev` label; a
changed secret changes the label and `up -d` recreates that service only.
Plain `docker compose up -d` skips this: use `--force-recreate` there.

#### Internal TLS

Every connection between containers is TLS, not only the ones to the
internet. The `keys` service makes a small certificate authority (CA) on the
first `up` and a certificate for each server: `db`, `valkey`, `rustfs`,
`gotenberg`, `api` and `web`. The CA can sign only those six DNS names (a
name constraint that also excludes every IP address and allows no real email
or URI name), so its key could not vouch for any internet site or address.
Clients check every certificate and its name; a plain connection is refused.
The RustFS console on port 9001 is TLS too (checked on rustfs 1.0.6), and it
is not published outside `private-net`.

| From | To | How |
| --- | --- | --- |
| Caddy | web, api | `reverse_proxy https://...` with `tls_trust_pool` |
| web | api | `https://api:4000`, `NODE_EXTRA_CA_CERTS` |
| api, worker, migrate | db | `PGSSLMODE=verify-full`; `pg_hba.conf` rejects TCP without TLS |
| api, worker | valkey | `rediss://`, TLS port only |
| api, worker, s3-init, backup | rustfs | `https://rustfs:9000` |
| worker | gotenberg | `https://gotenberg:3000` |

What stays plain, and why: the Postgres Unix socket (no network), and the
worker and backup metrics, which listen on `127.0.0.1` inside their own
containers only.

- Certificates last 825 days, and the CA 10 years. Each `up` re-issues a
  certificate that expires within 30 days and prints a warning 60 days before.
  A new certificate is loaded when its service restarts:
  `deploy/backup/deploy.sh restart`. If the CA key and certificate ever do not
  match (a crash while the CA was replaced), the next `up` makes a new CA and
  new certificates.
- To replace the CA and every certificate (for example if the `keys` volume
  may have been read), run `deploy/backup/deploy.sh run --rm keys rotate-tls`,
  then `deploy/backup/deploy.sh up -d` and `deploy/backup/deploy.sh restart`.
- `DATABASE_URL` and `MIGRATE_DATABASE_URL` carry no `?sslmode=`: compose sets
  `verify-full`. `init-env.sh --check` refuses a URL with another mode.

Check, after a deploy:

```sh
deploy/backup/deploy.sh exec db psql -U cre_owner -d cre -c \
  "SELECT usename, ssl FROM pg_stat_ssl JOIN pg_stat_activity USING (pid) WHERE datname = 'cre'"
deploy/backup/deploy.sh logs keys | tail -2
```

Every `cre_app` row shows `ssl` = `t`, and `keys` prints no warning.

#### Rotate the internal credentials

Do this once a year, or at once if the `keys` volume may have been read:

```sh
deploy/backup/deploy.sh run --rm keys rotate
deploy/backup/deploy.sh up -d
deploy/backup/deploy.sh restart valkey gotenberg api worker
```

`up` runs `s3-init`, which gives the RustFS users `cre-app` and `cre-mirror`
their new secrets; the restart loads the new passwords. The old S3 secrets
stop working at once. The RustFS access keys (the user names) do not change,
so no old user is left behind, and `s3-init` also removes any other RustFS
user it finds, so a user made by hand (a console user for debugging, say) is
gone after the first `up -d`. With backup on, restart `backup` too. Report jobs and S3 calls
fail for the few seconds between `up` and the restart. The
secrets in `.env.prod` are rotated with the table in
[incident.md](incident.md#4-rotate-secrets).

### Database roles

Two roles, two connection strings:

| Role | Used by | Variable | Rights |
|---|---|---|---|
| `cre_owner` (`POSTGRES_USER`, superuser in the image) | `migrate` only | `MIGRATE_DATABASE_URL` | owns the schema |
| `cre_app` | `api`, `worker` | `DATABASE_URL` | SELECT, INSERT, UPDATE, DELETE on tables; only SELECT and INSERT on `audit_log` |

The migration creates `cre_app` without a password. Every start of `migrate`
(after `up`) runs `ALTER ROLE cre_app WITH LOGIN PASSWORD ...` with the value
of `APP_DB_PASSWORD`, so the password never sits in a migration or in the
image.

- `deploy/init-env.sh` generates it (`openssl rand -hex 24`) and puts it in
  `.env.prod` twice: as `APP_DB_PASSWORD` and inside `DATABASE_URL`
  (`postgres://cre_app:<password>@db:5432/cre`). By hand, use
  the same command. A hex value needs no URL escaping. Keep it different from
  `POSTGRES_PASSWORD`; `--check` tests both.
- At startup, `api` and `worker` check which role they connect as. If it is a
  superuser, owns `audit_log` or can UPDATE it (for example an old `.env.prod`
  with `cre_owner` in `DATABASE_URL`), they log a warning that names the role
  and says to use `cre_app`. With `DB_REQUIRE_APP_ROLE=true` (set in
  `env.prod.example`) they refuse to start instead. It is off by default,
  including in the local `.env.example`, so an old local setup still starts.
  Compose passes it to both services.
- Rotate it by changing both values and redeploying: `migrate` sets the new
  password, then `api` and `worker` restart with the new `DATABASE_URL`.
- Check, after the first deploy: `deploy/backup/deploy.sh exec db psql -U cre_owner -d cre -c "SELECT usename FROM pg_stat_activity WHERE datname = 'cre'"`
  lists `cre_app` for the api and worker connections, and
  `... -c "SET ROLE cre_app; DELETE FROM audit_log"` answers `permission denied`.

### DNS and TLS

1. Add `A` (and `AAAA` if the host has IPv6) records for
   `conriskexpert.com` pointing to the server.
2. Open ports 80 and 443 to the internet; nothing else is published.
3. Caddy gets a Let's Encrypt certificate on first start (`ACME_EMAIL` in
   `.env.prod`). The `caddy-data` volume keeps it; do not delete the volume.

Check: `dig +short conriskexpert.com` prints the server address.

### Brevo (OTP e-mail)

1. In Brevo, add and verify the sending domain `conriskexpert.com`.
2. Publish the DNS records Brevo shows:
   - SPF: one TXT at the apex that includes Brevo, for example
     `v=spf1 include:spf.brevo.com ~all` (merge with any existing SPF).
   - DKIM: the `brevo1._domainkey` / `brevo2._domainkey` records Brevo gives.
   - DMARC: TXT `_dmarc` such as `v=DMARC1; p=none; rua=mailto:<ops mailbox>`;
     move to `quarantine` once reports are clean.
   - Brevo's `brevo-code` TXT verification record.
3. Create an SMTP key (SMTP & API, SMTP tab). `SMTP_USER` is the SMTP login
   shown there, `SMTP_PASSWORD` is the key.
4. Defaults in `compose.prod.yaml`: `smtp-relay.brevo.com`, port 587
   (STARTTLS), `SMTP_FROM=no-reply@conriskexpert.com`. Only `api` has
   outbound access (`egress-net`). In production the api refuses to send
   when the relay does not offer STARTTLS (`SMTP_REQUIRE_TLS` defaults to
   true; leave it unset).

Check: Brevo shows the domain as verified.

### Google sign-in

Without `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` the api still starts
and `/api/v1/auth/google/*` answers 503 `google_unavailable`. Production
requires both (`compose.prod.yaml`). To set it up:

1. In Google Cloud Console open APIs & Services, OAuth consent screen and
   configure it (External, scopes `openid` and `email`; the api asks for no others).
2. Credentials, Create credentials, OAuth client ID, type Web application.
3. Authorized redirect URI: `PUBLIC_BASE_URL` + `/api/v1/auth/google/callback`,
   for example `https://conriskexpert.com/api/v1/auth/google/callback`.
4. Authorized JavaScript origin: the value of `PUBLIC_BASE_URL`
   (`https://conriskexpert.com`).
5. Put the client id and secret in `.env.prod` as `GOOGLE_CLIENT_ID` and
   `GOOGLE_CLIENT_SECRET`. `PUBLIC_BASE_URL` must be set (it already is).
   Set `GOOGLE_REDIRECT_URL` only if the registered callback differs from
   the default above.
6. Redeploy the api and open the log-in page: the Google button should
   take you to `accounts.google.com`. The api's `POST /auth/google/start`
   (CSRF token plus body `{"intent":"login"}`) now answers 200 with an
   `authorization_url` on `accounts.google.com` instead of 503.

Optional limits: `RL_GOOGLE_IP_LIMIT`/`_WINDOW` (default 30 per 15m per IP)
and `RL_REPORT_REQUEST_LIMIT`/`_WINDOW` (default 10 per 10m per account).

### Logs

Production containers log to the host's systemd journal (`compose.prod.yaml`,
driver `journald`, tag `cre.<container>`). A log stays when its container is
recreated, and `deploy/backup/deploy.sh logs` still reads it.

1. **Keep it on disk, once per host:**

   ```sh
   sudo deploy/logs/setup.sh journald --retention-days 90 --max-size 2G
   ```

   The journal is readable by root and the groups journald gives access to:
   `systemd-journal`, and also `adm` on Debian and Ubuntu or `wheel` on RHEL,
   so check who is in them. The logs hold client IP addresses: choose the
   retention with the project owner (90 days is the default).

   Check: `journalctl -o cat CONTAINER_TAG=cre.cre-api-1 -n 3` prints recent
   api lines.

2. **Ship them off the host (ASVS V16.4.3).** Off until you run it, because it
   needs a second machine or a log service that accepts syslog over TLS. On the
   log host, set up rsyslog from `deploy/logs/receiver.conf.example`. Then on the
   app host:

   ```sh
   sudo apt-get install rsyslog rsyslog-gnutls
   sudo deploy/logs/setup.sh forward --host logs.example.net --ca /etc/cre/log-ca.crt
   ```

   rsyslog reads the journal, keeps only the `cre.*` lines, and sends them over
   TLS (port 6514, the log host's certificate and name checked). A disk queue
   of up to 1 GB holds the lines while the log host is down, so a restart of
   either side loses nothing. `--dry-run` prints the file first.
   `forward-off` stops it. If the host's `/etc/rsyslog.conf` already loads
   `imjournal` (RHEL family), remove that line from the generated file.

   Check: on the log host, `/var/log/cre/<app host>/<today>.log` grows when you
   open the site.

### Backup

Set `BACKUP_ENABLED=true` and the `BACKUP_*` variables (bucket at a
different provider or region from the app host). Details, schedule and
restore steps are in [restore.md](restore.md).
Without backup (staging only), set `BACKUP_ENABLED=false`.

## Cut a release

Run from a clone with push rights, on the commit staging accepted.

1. **Pick the commit and version.** Tag only commits on `main`: the
   release run fails for a commit that is not on `main`. The commit's
   `release` run on `main` succeeded. Bump the version by SemVer: patch for fixes,
   minor for features, major for breaking changes. A pre-release looks
   like `v1.4.0-rc.1`.

   ```sh
   gh run list --workflow release.yml --branch main --limit 5
   git tag --sort=-v:refname | head -3
   ```

2. **Tag and push.**

   ```sh
   git fetch origin
   git tag -a v1.4.0 -m "v1.4.0" <sha>
   git push origin v1.4.0
   ```

3. **Wait for the run.**

   ```sh
   gh run list --workflow release.yml --event push --limit 3
   ```

   Check: the run for `v1.4.0` succeeded. Its summary prints each image
   with the same digest for the SHA and the version tag, and
   `gh release view v1.4.0` shows the release with its notes.

Never move or delete a pushed version tag; cut a new version instead.

To rehearse without pushing anything, run the workflow by hand with
`dry_run` and a `version`:
`gh workflow run release.yml --ref main -f dry_run=true -f version=v0.0.0-dryrun`.
It builds the images and prints the tags a release would get.

## Every deploy

Run on the server, from the repository root. One command does the whole
upgrade; no exports are needed (it reads `.env.prod` and adds
`compose.prod.yaml` itself).

1. **Pick the version** (production) or the full 40-character SHA (staging),
   and check that its `release` run succeeded (see [Cut a release](#cut-a-release)):

   ```sh
   gh release list --limit 5
   ```

2. **See the plan.** It changes nothing (it only runs `git fetch --tags`):

   ```sh
   deploy/upgrade.sh --dry-run v1.4.0
   ```

   Read the [settings report](#new-settings-between-versions): new required
   settings must be added before the upgrade can run.

3. **Upgrade,** inside `tmux` or `screen` so a dropped SSH session does not
   stop it halfway (`tmux new -s upgrade`; after a drop, `tmux attach -t upgrade`):

   ```sh
   deploy/upgrade.sh v1.4.0
   ```

   Check: it ends with `==> Done`, the previous and the new version and the four
   `IMAGE_DIGEST_*` lines, and exit code 0. Exit 1 means it stopped with the
   reason and what to do; exit 2 means it stopped before any change because
   `.env.prod` needs new settings. Exit 130 means it was interrupted (Ctrl-C,
   hang-up or `TERM`) before `up -d`: `.env.prod`, `.env.digests` and the
   checkout are put back and the old version keeps running; run it again.
   If a run was killed hard (`kill -9`, power loss), just run it again too: it
   takes the running version from the last line of `.env.digests.log`, not
   from `IMAGE_TAG`, so `--rollback` still goes to the right version.

What to look at when it stops:

| Message | Meaning, and what to do |
| --- | --- |
| `the checkout has local changes` | A file in the clone was edited by hand (for example `deploy/compose/init/gotenberg-start.sh`). Settings belong in `.env.prod`. Keep the change aside with `git stash push -m "before v1.4.0"`, or drop it with `git checkout -- <file>`, then run again. |
| `unknown version` | No such tag after `git fetch --tags`. The script lists the latest tags. |
| `no images for v1.4.0` | The release build has not finished or failed (`gh run list --workflow release.yml --limit 3`), or the GHCR login expired (`docker login ghcr.io`). Nothing was changed. |
| `new required settings` (exit 2) | See [New settings between versions](#new-settings-between-versions). Nothing was changed. |
| `failed the check above` or `pull failed` | `.env.prod`, `.env.digests` and the checkout (branch or commit) are put back; the old version keeps running. Fix the named problem and run again. |
| `services are not healthy`, `api(unhealthy)`, `migrate(exit 1)`, `the health check failed` | It stops as soon as a service is `unhealthy` (Docker says so only after its health check retries ran out) or a one-shot job exits non-zero, else after `--timeout`. The new version is deployed but not healthy. Read `deploy/backup/deploy.sh ps -a` and `deploy/backup/deploy.sh logs --tail 50 <service>`, then fix forward or [roll back](#roll-back). |

Useful options: `--timeout 900` waits longer than the default 600 s for slow
hosts; `--help` lists them all.

After the first deploy, and after changes to mail, Google or backup, also do this:

- Sign up with an e-mail address: the OTP arrives from Brevo (check
  Brevo transactional logs if not).
- Sign in with Google: the callback returns to the app.
- Database roles: run the check in [Database roles](#database-roles).
- Backup: `deploy/backup/deploy.sh exec backup pgbackrest --stanza=cre info`
  shows a full backup in repo1, then run the restore check from
  [restore.md](restore.md).

### New settings between versions

A version can add settings to `deploy/compose/env.prod.example`. Before it
changes anything, `upgrade.sh` compares that file of the target version with
`.env.prod`. Only plain `KEY=value` and `# KEY=value` lines count; comment
prose is ignored (and `init-env.sh --check` refuses `export KEY=` lines).

- **Required** (an active `KEY=` line in the example, with no active line in
  `.env.prod`; a commented `# KEY=` there does not count): the upgrade stops with exit 2 and lists each key with its
  comments from the example. Add them by hand, or run
  `deploy/upgrade.sh --add-missing v1.4.0`: it appends them under
  `# added by upgrade.sh v1.4.0 on <date>` with the example value. A value of
  the form `CHANGEME-openssl-rand-hex-<n>` is generated as `init-env.sh` does
  (`openssl rand -hex <n>`); any other `CHANGEME` is left for you. It then
  stops: replace every `CHANGEME`, check with
  `bash deploy/init-env.sh --check .env.prod`, and run the upgrade again.
  `--add-missing` only ever appends and stops; with nothing required missing
  it says so and exits 0 without upgrading.
- **Optional** (a commented `# KEY=` placeholder in the example, in neither
  form in `.env.prod`): never blocks.
  The upgrade prints them as "new optional settings in this version" and
  appends them, still commented and with their comments, under
  `# added by upgrade.sh v1.4.0 on <date> (optional; defaults apply)`. While
  commented, the compose default applies; uncomment a line to change it and
  run `deploy/backup/deploy.sh up -d`.
- **No longer used** (an active key in `.env.prod` that the example does not
  list): reported, never deleted. A key you added on purpose shows up here too.

Existing lines are never changed, except `IMAGE_TAG`. Before the first write,
`.env.prod` is copied to `.env.prod.bak.<UTC timestamp>.<pid>` (mode kept); the file
is written in place, so its mode (600) stays, and an appended block always
starts on a new line. `--dry-run` shows the same report and changes nothing.

The `.env.prod.bak.*` copies hold every secret. After a good pull,
`upgrade.sh` keeps the newest 5 and deletes the older ones
(`UPGRADE_KEEP_BACKUPS`, a whole number from 1, changes it; anything else means 5). Delete the rest by hand once the
upgrade is verified and the team secret store is up to date.

### What upgrade.sh does, by hand

The steps below are what `deploy/upgrade.sh <version>` runs, in this order. Use
them when the script cannot run, or to understand where it stopped. Each step
has a check; do not go on if it fails. By hand, export the production files
first (`deploy.sh` also falls back to `.env.prod` with a notice when there is
no `.env`):

```sh
export ENV_FILE=.env.prod COMPOSE_EXTRA=compose.prod.yaml
```

`upgrade.sh` first refuses a checkout with local changes, runs
`git fetch --tags`, checks that the tag and its four images exist, and
compares the settings (above). Then:

1. **Back up `.env.prod` and the pins:** `cp -p .env.prod .env.prod.bak.$(date -u +%Y%m%d%H%M%S)`
   and `cp -p .env.digests .env.digests.before`. If anything fails before step 5,
   copy both back and check out the previous version: the old containers still run.

2. **Match the checkout.** The compose files must come from the same commit as the images.

   ```sh
   git fetch origin --tags && git checkout v1.4.0
   ```

   Check: `git describe --tags --exact-match` prints the version (for a SHA, `git rev-parse HEAD` prints it).

3. **Set the tag** in `.env.prod`: edit the line `IMAGE_TAG=v1.4.0`.

   Check: `grep ^IMAGE_TAG .env.prod` shows it, and `bash deploy/init-env.sh --check .env.prod` prints `ok`.

4. **Pin and pull the images.** The wrapper reads `ENV_FILE`, maps `BACKUP_ENABLED` to the `backup` profile, runs preflight, builds the backup image and adds each file in `COMPOSE_EXTRA` (space or comma separated; relative names resolve in `deploy/compose`) after `compose.yaml` and `compose.backup.yaml`. With `compose.prod.yaml`, `pull` first runs `init-env.sh --check`, then resolves `IMAGE_TAG` to the four digests and writes them to `.env.digests`.

   ```sh
   deploy/backup/deploy.sh pull --ignore-buildable
   ```

   Check: the output lists `IMAGE_DIGEST_API`, `_WORKER`, `_MIGRATE` and `_WEB`, and the four `cre-*` images show `Pulled`. `is not a release version` means `IMAGE_TAG` is `latest`, a branch or a short SHA. `cannot resolve the digest` or `denied` means the tag does not exist or the GHCR login in setup step 2 is missing or expired.

   `pull` writes `.env.digests` before the images download, so a pull that
   fails halfway leaves the new pin there: put the copy from step 1 back.
   After a good pull, `upgrade.sh` writes the version that ran before (the
   last `tag=` in `.env.digests.log`) to `.env.upgrade` (`UPGRADE_PREVIOUS`)
   for `--rollback`.

5. **Start.** The `migrate` service runs to completion before `api` and `worker` start. `up` runs the digests in `.env.digests` and refuses to start if they were pinned for another `IMAGE_TAG` (run step 4 again).

   ```sh
   deploy/backup/deploy.sh up -d
   ```

   Check: `deploy/backup/deploy.sh ps -a` lists every service healthy, the one-shot jobs `keys`, `s3-init` and `migrate` exited with 0, and no `mailpit`. If `s3-init` failed, read `deploy/backup/deploy.sh logs s3-init`. If `migrate` failed, read its log with `deploy/backup/deploy.sh logs migrate` and do not go on. (`upgrade.sh` polls this until it holds, up to `--timeout`.)

6. **Check health.** (`upgrade.sh` uses `PUBLIC_BASE_URL` from `.env.prod`.)

   ```sh
   curl -fsS https://conriskexpert.com/api/v1/healthz
   ```

   Check: HTTP 200. On failure, [roll back](#roll-back).

7. **Confirm the digest** that runs (`upgrade.sh` prints the pinned digests):

   ```sh
   tail -1 .env.digests.log
   docker inspect --format '{{.Config.Image}} {{index .Config.Labels "org.opencontainers.image.revision"}}' <container>
   ```

   Check: the log line shows the version and four digests, and each
   container's image is `...@sha256:` with the digest from that line. The
   revision label is the commit the version points to.

## Roll back

```sh
deploy/upgrade.sh --dry-run --rollback   # shows the version it goes back to
deploy/upgrade.sh --rollback
```

`--rollback` deploys `UPGRADE_PREVIOUS` from `.env.upgrade`: the version that
ran before the last `upgrade.sh` run, also after a failed one. Without that
file it uses the runbook rule: read `.env.digests.log` from the bottom and take
the first `tag=` that differs from the current one. A second `--rollback`
goes forward again. To go to another version, name it:
`deploy/upgrade.sh v1.3.2`.

Check: the new last line of `.env.digests.log` shows the previous version
with the same digests as its earlier deploy, and the health check answers 200.

Migrations are forward only. If the bad release ran one, restoring the old
images is not enough: restore from backup instead (see [restore.md](restore.md)),
or ship a fix forward. `upgrade.sh` refuses any target that lacks a migration
file the checkout has, and lists those files. This holds for `--rollback`, for
an older version you name, and for a hotfix tag cut from an older release
(say `v1.3.1` while `v1.4.0` runs). Add `--force` only when you know that
version works with the newer schema.

By hand: set `IMAGE_TAG` in `.env.prod` to the previous version and run steps 2
to 7 of [What upgrade.sh does, by hand](#what-upgradesh-does-by-hand) again
(check out that version in step 2). `pull` pins the version's digests again.

## PDF reports fail on a slow server

Symptom: report jobs end as failed or timed out on a small server, while the
same report renders fast on a bigger one. Gotenberg stops a render that runs
past its own limit (its default was 30s), and the worker also bounds each try.

See the cause in the logs:

```sh
deploy/backup/deploy.sh logs gotenberg | tail -20   # a 504 or "context deadline exceeded" is the render limit
deploy/backup/deploy.sh logs worker | grep -i "gotenberg"
```

If Gotenberg logs `process first start: context deadline exceeded` (often
followed by `browser start already in progress`), Chromium itself was slower
to start than `GOTENBERG_CHROMIUM_START_TIMEOUT` (default `90s`). Gotenberg
starts Chromium when the container boots (`--chromium-auto-start`) and again
after every 100 renders; raise that value for a very slow host. Gotenberg
waits for that start before its API comes up, for at most
`GOTENBERG_API_START_TIMEOUT` (default `120s`); keep it above the Chromium
value, or Gotenberg exits at boot with `[FATAL] starting api: waiting for
modules readiness`.

The worker log shows `pdf: gotenberg render failed: status 504` when Gotenberg
gave up first (raise `GOTENBERG_API_TIMEOUT`), or `pdf: post to gotenberg:
... context deadline exceeded` when the worker did (raise `PDF_TIMEOUT`). A
job failing with "timed out" and no such line means the whole job ran over
`REPORT_TIMEOUT`.

Raise them in `.env.prod`, always in this order:

```
GOTENBERG_API_TIMEOUT  <  PDF_TIMEOUT,   PDF_TIMEOUT * 2 + 1s  <=  REPORT_TIMEOUT  <  30m
        90s                 120s                              5m
```

- `GOTENBERG_API_TIMEOUT` (default `90s`): how long Gotenberg lets one render
  run. The start script refuses a value that is not a positive duration such
  as `90s` or `2m`, and the container stops with that message.
- `PDF_TIMEOUT` (default `120s`): how long the worker waits for one try. It
  must be longer than Gotenberg's limit so Gotenberg answers first, with a
  clear error. A report is tried twice, so two tries plus the half-second
  pause must fit in `REPORT_TIMEOUT`; the worker refuses to start otherwise
  and names the two variables.
- `REPORT_TIMEOUT` (default `5m`): the limit for the whole report job. It must
  stay under 30m. The stuck-job sweep waits this long plus `JOB_STUCK_MARGIN`
  (10m), so raising it only delays the sweep.

For example, for renders that take about 2 minutes: `GOTENBERG_API_TIMEOUT=3m`,
`PDF_TIMEOUT=4m`, `REPORT_TIMEOUT=10m`. Then recreate both services:

```sh
deploy/backup/deploy.sh up -d gotenberg worker
```

Check: `deploy/backup/deploy.sh exec gotenberg env | grep API_TIMEOUT` shows the
value, and a new report finishes.

## Restore and backups

Backups, the restore procedure and the automatic restore check are in [restore.md](restore.md).

## Staging acceptance checklist (IO-80)

- [ ] Real OTP delivered through Brevo
- [ ] Google sign-in completes
- [ ] First full backup in the S3-compatible bucket, restore check passes
- [ ] Running images match the digests pinned for the intended version or SHA
- [ ] `timedatectl` on the host shows `System clock synchronized: yes`
- [ ] `journalctl CONTAINER_TAG=cre.cre-api-1 -n 1` shows an api line, and the journal is persistent
