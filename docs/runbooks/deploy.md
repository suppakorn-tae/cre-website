# Deploy runbook: production (conriskexpert.com)

Run production from a release. CI builds the images, the server pulls them, and a person starts every deploy.
Running on your own machine instead? See [dev.md](dev.md).
Long background (secrets, TLS, settings, by-hand steps) is in [deploy-reference.md](deploy-reference.md).

Spec: Architecture v2.3 with decisions v2.16 (Stack, Networking, Backup and recovery, Kubernetes-readiness 1 and 6; v2.13 fixed the domain, Brevo and the S3-compatible backup repository).
Files: [`compose.prod.yaml`](../../deploy/compose/compose.prod.yaml), [`Caddyfile.prod`](../../deploy/compose/Caddyfile.prod), [`env.prod.example`](../../deploy/compose/env.prod.example), [`release.yml`](../../.github/workflows/release.yml).

## Start here

| I want to                                    | Go to                                                |
| -------------------------------------------- | ---------------------------------------------------- |
| Prepare a new server (once)                  | [Set up a new server](#set-up-a-new-server)          |
| Be guided through that setup                 | `deploy/install.sh` ([walkthrough](#set-up-a-new-server)) |
| Make a version from the commit staging liked | [Cut a release](#cut-a-release)                      |
| Put a version on the server                  | [Deploy a version](#deploy-a-version)                |
| Go back to the previous version              | [Roll back](#roll-back)                              |
| Serve visitors over IPv6                     | [Enable IPv6 (optional)](#enable-ipv6-optional)      |
| Fix an error                                 | [Troubleshooting](#troubleshooting)                  |
| Look up a detail                             | [deploy-reference.md](deploy-reference.md#contents)  |
| Restore data, or handle a security event     | [restore.md](restore.md), [incident.md](incident.md) |

Order for a new site: set up the server once, then cut a release, then deploy it. After that, repeat cut a release and deploy.

## How a deploy flows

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

- Production never builds on the server. Every push to `main` builds all four images, tagged by the full commit SHA.
- A release is a SemVer git tag (`v1.4.0`). It adds the version tag to the images of that commit and creates a GitHub release with notes.
- Production deploys a version. Staging may deploy a full SHA. The first version is `v1.0.0`.
- What runs is pinned by digest: see [Image tags and digests](deploy-reference.md#image-tags-and-digests).

## Set up a new server

Goal: a server that can run its first deploy. Do it once.
Needs: a Linux host, a domain, and accounts at Brevo and Google Cloud.
Run commands on the server, from the repository root, unless a step says otherwise.

**Walkthrough:** [`deploy/install.sh`](../../deploy/install.sh) goes through the steps below in order. It checks each one, skips what is already done, and asks before every change and before anything runs as root. If Docker is missing, it offers Docker's official convenience script (`get.docker.com`), lets you read it first, and then adds the deploy user to the `docker` group. It asks whether backups are on (production) or off (staging may run without them). Steps only a person can do (Brevo, Google, the secret store, the first admin, the checklist) are remembered in `.env.install`. Stop at any point and run it again to go on.

```sh
deploy/install.sh                  # the walkthrough
deploy/install.sh --manual         # print every step and its commands; run nothing
deploy/install.sh --list           # which steps are done
deploy/install.sh --step env       # run one step
```

It also asks whether the site is behind the Cloudflare proxy (orange cloud); if so it writes `EDGE_PROXY=cloudflare`, tells you where the Origin CA files go and what to turn on in Cloudflare, and does not warn that the domain points elsewhere.

`--domain`, `--backup on|off`, `--edge none|cloudflare` and `--version` answer those questions up front. Doing it by hand works just as well: follow the steps below.

1. Prepare the host: Docker Engine 28 or newer with Compose 2.32 or newer, a deploy user in the `docker` group, a clone of this repository, and ports 80 and 443 open to the internet (nothing else is published).

   ```sh
   sh deploy/check-docker.sh
   ```

   [`deploy/check-docker.sh`](../../deploy/check-docker.sh) reads both versions and stops if one is too old. `make up` and `deploy.sh up` run it too.

   Check: it prints `check-docker: Docker Engine <v>, Compose <v>` and exits 0.

2. Keep the clock in sync. Sessions, one-time codes, Google token checks, backup schedules and the audit log all use the host clock ([why](deploy-reference.md#clock)). Leave the time zone as it is.

   ```sh
   sudo timedatectl set-ntp true
   ```

   Check: `timedatectl` shows `System clock synchronized: yes` and `NTP service: active`.

3. Log in to the image registry. Skip it if the packages are public. Use a read-only token.

   ```sh
   docker login ghcr.io
   ```

   Check: it prints `Login Succeeded`.

4. Point the domain at the server and choose how visitors reach it ([details](deploy-reference.md#dns-and-tls)).

   - **Without the Cloudflare proxy** (`EDGE_PROXY=none`, the default; any DNS provider, or Cloudflare with the grey cloud): an `A` record for `conriskexpert.com`. Add no `AAAA` record yet: IPv6 visitors would show Docker's gateway address until you [enable IPv6](#enable-ipv6-optional). Caddy gets its Let's Encrypt certificate on first start.

     ```sh
     dig +short conriskexpert.com
     ```

     Check: it prints the server address.

   - **Behind the Cloudflare proxy** (`EDGE_PROXY=cloudflare`, orange cloud): the same `A` record, proxied. The name then resolves to Cloudflare, not to this server, so `dig` shows Cloudflare addresses. Do the dashboard steps in [Mode cloudflare](deploy-reference.md#mode-cloudflare) (SSL mode Full (strict), an Origin CA certificate, Authenticated Origin Pulls) and put `origin.pem` and `origin.key` in `.cloudflare/` before step 7's check. There is no Let's Encrypt in this mode.

     Check: `dig +short conriskexpert.com` prints Cloudflare addresses, and the Origin CA files are in `.cloudflare/`.

   To change the mode later, follow [Switch modes](deploy-reference.md#switch-modes): the order matters.

5. Set up Brevo for OTP e-mail: verify the sending domain, publish SPF, DKIM, DMARC and `brevo-code` records, and create an SMTP key. Follow [Brevo](deploy-reference.md#brevo-otp-e-mail).

   Check: Brevo shows the domain as verified.

6. Set up Google sign-in: an OAuth client with the redirect URI and origin of the site. Follow [Google sign-in](deploy-reference.md#google-sign-in).

   Check: you hold a client id and a client secret.

7. Write the env file. [`deploy/init-env.sh`](../../deploy/init-env.sh) writes `.env.prod` (mode 600) from [`env.prod.example`](../../deploy/compose/env.prod.example). It makes the random secrets, keeps the database passwords equal in `DATABASE_URL`, asks for the rest and never prints a secret. Value rules and the manual fallback: [Secrets](deploy-reference.md#secrets).

   ```sh
   deploy/init-env.sh --domain conriskexpert.com
   ```

   Behind the Cloudflare proxy add `--edge-proxy cloudflare`, which writes `EDGE_PROXY=cloudflare`; `deploy/init-env.sh --check` then also looks at the Origin CA files (they must exist, match and cover the domain). Answer the prompts: the ACME e-mail (asked in both modes, only used without the proxy), the registry and the image tag, then `SMTP_USER` and `SMTP_PASSWORD` (step 5) and `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` (step 6). Fill the backup values now or in step 9.

   A value must be plain (letters, digits and `. _ ~ : / @ % + , = ? -`); the script refuses others, and `--check` flags them in an existing file ([why](deploy-reference.md#value-rules)).

   Check: `deploy/init-env.sh --check` lists only the values you have not filled yet. After step 9 it prints `.env.prod ok`.

8. Copy every secret from `.env.prod` to the team secret store. Keep `BACKUP_CIPHER_PASS` off the server's own backup bucket. Never paste `.env.prod` in tickets or chat.

   Check: a teammate can find each secret in the store ([which ones](deploy-reference.md#where-secrets-live)).

9. Set up backups. Set `BACKUP_ENABLED=true` and the `BACKUP_*` values in `.env.prod`, with two buckets at a different provider or region: `BACKUP_S3_BUCKET` and an object-lock `BACKUP_LOCK_S3_BUCKET`. Staging without backup: `BACKUP_ENABLED=false`, with the `BACKUP_*` values left empty, not deleted, so `upgrade.sh` still finds the keys (`install.sh --backup off` writes it that way). Details and restore steps: [restore.md](restore.md).

   ```sh
   deploy/init-env.sh --check
   ```

   Check: it prints `.env.prod ok`.

10. Keep the logs on disk. [`deploy/logs/setup.sh`](../../deploy/logs/setup.sh) writes a journald drop-in so container logs stay for 90 days, at most 2 GB. Run it once per host. To ship logs to another host, see [Logs](deploy-reference.md#logs).

    ```sh
    sudo deploy/logs/setup.sh journald --retention-days 90 --max-size 2G
    ```

    Check: it exits 0. After the first deploy, `journalctl -o cat CONTAINER_TAG=cre.cre-api-1 -n 3` prints recent api lines.

11. Run the first deploy: [Deploy a version](#deploy-a-version). You have no release yet on a new site, so [cut one first](#cut-a-release) (`v1.0.0`) or deploy a full SHA on staging.

    Check: [Deploy a version](#deploy-a-version) step 5 passes.

12. Make the first admin. Sign up on the site with the admin's e-mail and enter the code, then run [`deploy/grant-admin.sh`](../../deploy/grant-admin.sh). It asks for the e-mail, asks you to confirm, sets the role and writes a `user_role_change` row to the audit log in one transaction. Later admins: an admin changes the role at `/admin/users`.

    ```sh
    deploy/grant-admin.sh
    ```

    Check: it prints `<e-mail> is now an admin`, and `/admin/users` loads after a reload.

13. Go through the [staging acceptance checklist](deploy-reference.md#staging-acceptance-checklist).

    Check: every item is ticked.

Done when: the checklist passes on the server.

Start over with the env file: `deploy/init-env.sh --force` replaces it and keeps the old file as `.env.prod.bak.<timestamp>`. Delete that backup after the secrets are in the store.

## Cut a release

Goal: a version tag (`v1.4.0`) on the commit staging accepted, with images and a GitHub release.
Needs: push rights, and a commit on `main` whose `release` run succeeded (the release run fails for a commit that is not on `main`).

1. Pick the commit and the next version. Bump by SemVer: patch for fixes, minor for features, major for breaking changes. A pre-release looks like `v1.4.0-rc.1`.

   ```sh
   gh run list --workflow release.yml --branch main --limit 5
   git tag --sort=-v:refname | head -3
   ```

   Check: the commit's run shows success, and you know the last version.

2. Tag the commit and push the tag.

   ```sh
   git fetch origin
   git tag -a v1.4.0 -m "v1.4.0" <sha>
   git push origin v1.4.0
   ```

   Check: `git ls-remote --tags origin v1.4.0` lists the tag.

3. Wait for the release run.

   ```sh
   gh run list --workflow release.yml --event push --limit 3
   ```

   Check: the run for `v1.4.0` succeeded. Its summary prints each image with the same digest for the SHA and the version tag, and `gh release view v1.4.0` shows the release with its notes.

Done when: step 3 passes. Go to [Deploy a version](#deploy-a-version).

Undo: never move or delete a pushed version tag. Cut a new version instead.
Rehearse without pushing anything: `gh workflow run release.yml --ref main -f dry_run=true -f version=v0.0.0-dryrun` builds the images and prints the tags a release would get.

## Deploy a version

Goal: the server runs the version you name, pinned by digest.
Needs: [set up](#set-up-a-new-server) done, and a release whose run succeeded ([Cut a release](#cut-a-release)). Production deploys a version; staging may use the full 40-character SHA.
Run commands on the server, from the repository root.

1. Pick the version.

   ```sh
   gh release list --limit 5
   ```

   Check: your version is listed.

2. See the plan. It changes nothing (it only runs `git fetch --tags`).

   ```sh
   deploy/upgrade.sh --dry-run v1.4.0
   ```

   `deploy/upgrade.sh --help` lists every option. `deploy/upgrade.sh --status` shows the running, previous and latest version and the services.

   Or run `deploy/upgrade.sh` with no arguments to open the menu. It shows what runs now and offers upgrade to the latest version, pick a version, roll back, dry run, add missing settings and status. An upgrade from the menu prints this plan first and asks before it changes anything.

   Check: it prints the plan and exits 0. New required settings are listed with `STOP: add the required settings first`; add them before step 4 ([how](deploy-reference.md#new-settings-between-versions)).

3. Open a terminal that survives a dropped SSH session. After a drop, `tmux attach -t upgrade`.

   ```sh
   tmux new -s upgrade
   ```

   Check: you are in a tmux session. (`screen` works too.)

4. Upgrade. [`deploy/upgrade.sh`](../../deploy/upgrade.sh) checks out the tag, sets `IMAGE_TAG` in `.env.prod`, runs [`deploy/backup/deploy.sh`](../../deploy/backup/deploy.sh) `pull` (pins the four images by digest) and `up -d` (makes the internal credentials, runs `migrate`, then starts the services), waits for health and checks `/api/v1/healthz`. The same steps by hand are in [What upgrade.sh does, by hand](deploy-reference.md#what-upgradesh-does-by-hand).

   ```sh
   deploy/upgrade.sh v1.4.0
   ```

   The first upgrade to a version with the client-address fix (#359) recreates `private-net` and the containers on it, so expect a short outage ([details](deploy-reference.md#client-address-and-private-net)). If Compose refuses ("active endpoints"), run `deploy/backup/deploy.sh down` once, never with `-v`, then `deploy/upgrade.sh v1.4.0` again.

   On a terminal the output has colour: `✓` done, `!` needs a look, `✗` failed. `NO_COLOR=1` or `--no-color` turns it off, and piped output (`| tee upgrade.log`) is always plain.

   Check: it ends with `Done` (`==> Done` in plain output), the previous and the new version, the four `IMAGE_DIGEST_*` lines, and exit code 0. Other exit codes: [upgrade.sh stops](#upgradesh-stops).

5. Verify from the server.

   ```sh
   curl -fsS https://conriskexpert.com/api/v1/healthz
   deploy/backup/deploy.sh ps -a
   tail -1 .env.digests.log
   ```

   Check: HTTP 200. Every service is healthy and `keys`, `s3-init` and `migrate` exited with 0. The last log line shows the version and four digests, each `...@sha256:` as in the container images.

6. After the first deploy with the client-address fix (#359), and after any change to the internal network, check that the app sees the visitor's address, not Docker's.

   ```sh
   deploy/backup/deploy.sh logs api | grep "TRUSTED_PROXIES is empty"
   ```

   Check: it prints nothing. Then sign in from your own machine: `/account/devices` shows your network (IPv4 /24 or IPv6 /48) for this device, not a `172.x` address. Sessions and audit rows from before keep the Docker address; only new sign-ins are right. Otherwise see [the devices page shows a Docker address](#the-devices-page-shows-a-docker-address).

7. After the first deploy, and after changes to mail, Google or backup, check the app.

   - Sign up with an e-mail address. Check: the OTP arrives (see Brevo's transactional logs if not).
   - Sign in with Google. Check: the callback returns to the app.
   - Database roles: run the [check](deploy-reference.md#database-roles). Check: the api and worker connect as `cre_app`.
   - Backup: `deploy/backup/deploy.sh exec backup pgbackrest --stanza=cre info`. Check: it shows a full backup in repo1. Then run the restore check in [restore.md](restore.md).

Done when: steps 4 to 7 pass.

Stop or undo:

- Ctrl-C, a hang-up or `TERM` before `up -d` (exit 130): `.env.prod`, `.env.digests` and the checkout are put back, and the old version keeps running. Run it again.
- A hard kill (`kill -9`, power loss): run it again. It takes the running version from the last line of `.env.digests.log`.
- Unhealthy after `up -d`: [Roll back](#roll-back).

## Roll back

Goal: go back to the version that ran before.
Needs: the last `upgrade.sh` run recorded it in `.env.upgrade`. Without that file it reads `.env.digests.log` from the bottom and takes the first `tag=` that differs from the current one.

1. See which version it goes back to.

   ```sh
   deploy/upgrade.sh --dry-run --rollback
   ```

   Check: it prints `rolling back from <current> to <previous>`.

2. Roll back.

   ```sh
   deploy/upgrade.sh --rollback
   ```

   Check: it ends with `Done` and exit code 0.

3. Verify.

   ```sh
   tail -1 .env.digests.log
   curl -fsS https://conriskexpert.com/api/v1/healthz
   ```

   Check: the last line shows the previous version with the same digests as its earlier deploy, and the health check answers 200.

Notes:

- A second `--rollback` goes forward again. To go to another version, name it: `deploy/upgrade.sh v1.3.2`.
- **Migrations are forward only.** If the bad release ran one, restoring the old images is not enough: restore from backup ([restore.md](restore.md)) or ship a fix forward. `upgrade.sh` refuses any target that lacks a migration file the checkout has (also for an older version you name, and for a hotfix tag cut from an older release), and lists those files. Add `--force` only when you know that version works with the newer schema.
- Without the script: set `IMAGE_TAG` to the previous version and run the by-hand steps again ([What upgrade.sh does, by hand](deploy-reference.md#what-upgradesh-does-by-hand), steps 2 to 7).

## Enable IPv6 (optional)

Goal: visitors on IPv6 reach the site, and the devices page and the audit log show their own network.
Needs: the site already runs ([Deploy a version](#deploy-a-version)), a public IPv6 address on the host with ports 80 and 443 open to it, Docker Engine 28 or newer, and `sudo`. Run commands on the server.

Until you do all of this, keep the `AAAA` record out of DNS. Without the two Docker settings in step 2, an IPv6 visitor reaches Caddy through Docker's proxy and shows Docker's gateway address in the sessions and the audit log. That is why no `AAAA` record is published today. IPv4 visitors are not affected either way. Why: [IPv6 on public-net](deploy-reference.md#ipv6-on-public-net).

1. Check that the host has a public IPv6 address.

   ```sh
   ip -6 addr show scope global
   ```

   Check: it lists an `inet6` address that is not `fd..` or `fe80::`.

2. Set the Docker daemon. Add these two keys to `/etc/docker/daemon.json`, next to any keys already there (the file is JSON: commas between keys, none after the last).

   ```json
   {
     "ip6tables": true,
     "userland-proxy": false
   }
   ```

   `ip6tables` lets Docker write the IPv6 forwarding rules (current Docker does by default; the line makes it explicit). `userland-proxy: false` makes the kernel forward published ports, which keeps the visitor's address. You do not need `ipv6` or `fixed-cidr-v6`: they only change Docker's default bridge, which this stack does not use.

   Restart Docker. Every container on the host restarts, so this is a short outage. Containers here have `restart: always`; check the services come back.

   ```sh
   sudo systemctl restart docker
   deploy/backup/deploy.sh ps -a
   ```

   Check: every service is healthy again, and `docker info | grep EnableUserlandProxy` prints `EnableUserlandProxy: false` (on Docker 28, which does not print it, `pgrep -a docker-proxy` prints nothing after step 4).

3. Turn the flag on in `.env.prod`. `PUBLIC_NET_SUBNET6` is optional; change it only if the host already uses `fd00:c4e:1::/64`.

   ```sh
   echo 'PUBLIC_NET_IPV6=true' >> .env.prod
   ```

   Check: `deploy/init-env.sh --check` prints `.env.prod ok`.

4. Deploy. `up -d` recreates `public-net` and Caddy (a few seconds). The certificate is kept in the `caddy-data` volume. Later `upgrade.sh` runs keep the flag.

   ```sh
   deploy/backup/deploy.sh up -d
   ```

   Check: no `warning: PUBLIC_NET_IPV6 is on but the Docker daemon still has the userland proxy`, `docker network inspect cre_public-net --format '{{.EnableIPv6}}'` prints `true`, and `curl -fsS https://conriskexpert.com/api/v1/healthz` returns 200.

5. Add the `AAAA` record for `conriskexpert.com` with the host's public IPv6 address from step 1.

   ```sh
   dig +short AAAA conriskexpert.com
   ```

   Check: it prints that address (after the record's TTL).

6. Check from outside, on a machine with IPv6.

   ```sh
   curl -6 -fsS https://conriskexpert.com/api/v1/healthz
   ```

   Check: HTTP 200. Then sign in over IPv6 and open `/account/devices`. The current device shows your IPv6 network (a `/48`, such as `2001:db8:1234::/48`), not `172.x` and not `fd00:c4e:1::1`. If it shows the gateway, see [the devices page shows a Docker address](#the-devices-page-shows-a-docker-address).

Done when: step 6 passes.

Undo: delete the `AAAA` record, remove `PUBLIC_NET_IPV6` from `.env.prod` and run `deploy/backup/deploy.sh up -d`. Leave the daemon settings.

## Troubleshooting

Find the message, read the cause, apply the fix. Service logs: `deploy/backup/deploy.sh logs --tail 50 <service>`.

### upgrade.sh stops

`upgrade.sh` exit codes: 0 done, 1 failed with the reason and what to do, 2 stopped before any change because `.env.prod` needs new settings, 130 interrupted before `up -d` (state put back).

| Symptom or exact message                                                                   | Cause                                                                                                                                                                                     | Fix                                                                                                                                                                                  |
| ------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `the checkout has local changes`                                                           | A file in the clone was edited by hand (for example `deploy/compose/init/gotenberg-start.sh`).                                                                                            | Settings belong in `.env.prod`. Keep the change aside with `git stash push -m "before v1.4.0"`, or drop it with `git checkout -- <file>`. Run again.                                 |
| `unknown version`                                                                          | No such tag after `git fetch --tags`. The script lists the latest tags.                                                                                                                   | Use one of the listed tags.                                                                                                                                                          |
| `no images for v1.4.0`                                                                     | The release build has not finished or failed, or the GHCR login expired. Nothing was changed.                                                                                             | `gh run list --workflow release.yml --limit 3`, or `docker login ghcr.io`. Run again.                                                                                                |
| `new required settings` (exit 2)                                                           | The version added settings that `.env.prod` lacks. Nothing was changed.                                                                                                                   | [New settings between versions](deploy-reference.md#new-settings-between-versions): add them, or run `deploy/upgrade.sh --add-missing v1.4.0`, fill each `CHANGEME`, then run again. |
| `failed the check above` or `pull failed`                                                  | `.env.prod` failed `init-env.sh --check`, or the pull failed. `.env.prod`, `.env.digests` and the checkout are put back. The old version keeps running.                                   | Fix the named problem and run again.                                                                                                                                                 |
| `pull access denied for cre-pgbackrest` | Backup is on, and the checkout is from before #366. `db` runs the locally built `cre-pgbackrest:local`, and `pull` tried to fetch it from a registry. Nothing was changed. | Upgrade to a version with #366, which never pulls that image (`DB_PULL_POLICY=never`). Until then, upgrade by hand ([What upgrade.sh does, by hand](deploy-reference.md#what-upgradesh-does-by-hand)) with `DB_PULL_POLICY=never deploy/backup/deploy.sh pull --ignore-buildable`. |
| `... is not a release version` (from `deploy.sh`)                                          | `IMAGE_TAG` is `latest`, a branch or a short SHA.                                                                                                                                         | Use a release version (`v1.4.0`) or the full 40-character SHA.                                                                                                                       |
| `cannot resolve the digest` or `denied`                                                    | The tag does not exist, or the GHCR login is missing or expired.                                                                                                                          | Check the tag with `gh release list`. `docker login ghcr.io`.                                                                                                                        |
| `the checkout has migrations that v1.3.2 lacks`                                            | The target is older than a migration that already ran. Migrations are forward only.                                                                                                       | Restore from backup ([restore.md](restore.md)) or ship a fix forward. `--force` only if you know the old version works with the newer schema.                                        |
| `services are not healthy`, `api(unhealthy)`, `migrate(exit 1)`, `the health check failed` | A service turned `unhealthy` (Docker says so after its retries) or a one-shot job exited non-zero; else `--timeout` ran out (default 600 s). The new version is deployed but not healthy. | Read `deploy/backup/deploy.sh ps -a` and the service log. Then fix forward or [roll back](#roll-back). On a slow host, run again with `--timeout 900`.                               |

### Containers will not start

| Symptom or exact message                                                                           | Cause                                                                                                                           | Fix                                                                                                                                           |
| -------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `cannot access path ... cre_keys/_data/rustfs` (any `.../cre_keys/_data/<service>`)                | The `keys` job has not made the folders yet. Docker checks each keys-volume subpath when it creates a container.                | Use `deploy/backup/deploy.sh up -d` (or `upgrade.sh`): it runs `keys` first. By hand: `deploy/backup/deploy.sh run --rm keys`.                |
| `getent unable to find entry "10001:10001" in passwd database`                                     | Docker is too old (for example Engine 27.4 with Compose 2.31).                                                                  | Update to Docker Engine 28 or newer and Compose 2.32 or newer. Check with `sh deploy/check-docker.sh`.                                        |
| `RUSTFS_ACCESS_KEY_FILE points to an unreadable file` (or any `*_FILE` variable, from any service) | A container was started by hand (`docker start`). Compose copies the secret files into a container only in `docker compose up`. | Run `deploy/backup/deploy.sh up -d`.                                                                                                          |
| `deploy.sh: no ENV_FILE and no .env; using .env.prod with compose.prod.yaml`                       | Not an error. On the server only `.env.prod` exists, so the wrapper uses it.                                                    | Nothing.                                                                                                                                      |
| `FAIL <KEY> is still CHANGEME` (or another `FAIL ...`) from `init-env.sh --check`                  | A placeholder, a short secret, a loose file mode or a bad value is left in `.env.prod`.                                         | Fix the key it names, then `deploy/init-env.sh --check`. The rules are in [Secrets](deploy-reference.md#secrets).                             |
| `api` or `worker` logs a warning about the role, or refuses to start (`DB_REQUIRE_APP_ROLE=true`)  | `DATABASE_URL` connects as `cre_owner` or another role that can change `audit_log`.                                             | Use the `cre_app` URL: [Database roles](deploy-reference.md#database-roles).                                                                  |
| `keys: warning: the <service> certificate expires within 60 days`                                  | An internal certificate is near its end. Each `up` renews one that expires within 30 days.                                      | Run `deploy/backup/deploy.sh up -d` then `deploy/backup/deploy.sh restart`. See [Internal TLS](deploy-reference.md#internal-tls).             |
| A changed secret in `.env.prod` has no effect                                                      | Compose does not notice a secret file's new content.                                                                            | `deploy/backup/deploy.sh up -d` (it recreates the services whose secrets changed). With plain `docker compose up -d`, add `--force-recreate`. |

### App problems

| Symptom or exact message                                               | Cause                                                             | Fix                                                                                                                         |
| ---------------------------------------------------------------------- | ----------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| The OTP e-mail does not arrive                                         | Brevo domain not verified, a wrong SMTP key, or the relay failed. | Check Brevo's transactional logs and `deploy/backup/deploy.sh logs api`. See [Brevo](deploy-reference.md#brevo-otp-e-mail). |
| `/api/v1/auth/google/*` answers 503 `google_unavailable`               | `GOOGLE_CLIENT_ID` or `GOOGLE_CLIENT_SECRET` is empty.            | Set both in `.env.prod`, then `deploy/backup/deploy.sh up -d`. See [Google sign-in](deploy-reference.md#google-sign-in).    |
| A PDF report ends as failed or "timed out", or Gotenberg exits at boot | Chromium or the render is slower than the limits.                 | [Gotenberg or PDF reports fail](#gotenberg-or-pdf-reports-fail).                                                            |
| Something is wrong and may be an attack                                | A security event.                                                 | [incident.md](incident.md).                                                                                                 |

#### The devices page shows a Docker address

`/account/devices` (or an audit row) shows `172.x` or `fd00:c4e:1::` instead of the visitor's network.

| Cause                                                                                                                                                         | How to tell                                                                                                                                      | Fix                                                                                                                                                                             |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A version from before the client-address fix (#359), or the stack was never recreated after it                                                                | `deploy/backup/deploy.sh logs api \| grep "TRUSTED_PROXIES is empty"` prints a line                                                              | [Deploy a version](#deploy-a-version) with a version that has the fix. If Compose refuses ("active endpoints"), `deploy/backup/deploy.sh down` once (never `-v`), then `up -d`. |
| The visitor came over IPv6 and the Docker daemon lacks the IPv6 settings                                                                                      | Only IPv6 visitors show the address, and it is the gateway of `public-net` (`172.x.0.1`)                                                         | [Enable IPv6](#enable-ipv6-optional): set `ip6tables` and `userland-proxy: false`, restart Docker, set `PUBLIC_NET_IPV6=true`. Until then remove the `AAAA` record.             |
| `CADDY_PRIVATE_IP`, `PRIVATE_NET_SUBNET` and `PRIVATE_NET_RANGE` were not moved together, or `TRUSTED_PROXIES` was set to another address in an override file | `deploy/backup/deploy.sh config \| grep -E 'TRUSTED_PROXIES\|ipv4_address'` shows `TRUSTED_PROXIES` other than Caddy's `ipv4_address` plus `/32` | Set all three overrides together ([the rule](deploy-reference.md#client-address-and-private-net)), drop any `TRUSTED_PROXIES` override, then `deploy/backup/deploy.sh up -d`.   |

Rows written before the fix keep the Docker address. Only new sign-ins are right.

#### Behind the Cloudflare proxy

Only with `EDGE_PROXY=cloudflare` ([mode](deploy-reference.md#mode-cloudflare)).

| Symptom or exact message                                                                  | Cause                                                                                               | Fix                                                                                                                                                                          |
| ----------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `FAIL EDGE_PROXY=cloudflare: .../origin.pem is missing` (or `origin.key`, `is not the key of`, `does not cover`, `has expired`) from `init-env.sh --check` | The Origin CA files are not where `CLOUDFLARE_ORIGIN_DIR` (default `.cloudflare/`) says, or do not belong together. | Put the certificate and key from the dashboard there, key mode 600, then `deploy/init-env.sh --check`.                                                                       |
| Cloudflare shows error 525 or 526                                                         | SSL mode is Full (strict) and the origin certificate is missing, expired or for another host, or the server runs `EDGE_PROXY=none` with a self-signed one. | Fix the files and `deploy/backup/deploy.sh up -d`. A Let's Encrypt certificate also works with Full (strict), so `EDGE_PROXY=none` is a way back ([switch modes](deploy-reference.md#switch-modes)). |
| Cloudflare shows error 521 or 522                                                         | Caddy is down, or ports 80 and 443 are closed to Cloudflare's ranges.                               | `deploy/backup/deploy.sh ps` and `logs caddy`. Open 443 to the internet or at least to Cloudflare's ranges.                                                                  |
| Every visitor gets a TLS error or `certificate required` when browsing straight to the server | Expected: Authenticated Origin Pulls refuses everything that is not Cloudflare.                     | Use the domain through Cloudflare.                                                                                                                                           |
| The devices page or an audit row shows a Cloudflare address (`104.x`, `172.64.x`, `2606:4700:`) | The request came from a range that is not in `cloudflare-ips.caddy` (Cloudflare added one), or without `CF-Connecting-IP`. | Run `deploy/cloudflare-ips.sh`, commit the diff, deploy the new version. Between releases, check [Cloudflare's lists](https://www.cloudflare.com/ips/).                        |
| Caddy fails with `loading certificates` or `file does not exist`                         | The `.cloudflare` folder is missing: compose does not create it.                                   | `mkdir -p .cloudflare`, add the two files, `deploy/backup/deploy.sh up -d`.                                                                                                  |

### Gotenberg or PDF reports fail

Goal: find which limit was hit, then raise it.
Gotenberg renders the PDFs. It starts Chromium at boot (`--chromium-auto-start`) and again after every 100 renders. The settings are read by [`gotenberg-start.sh`](../../deploy/compose/init/gotenberg-start.sh).

1. Read the logs.

   ```sh
   deploy/backup/deploy.sh logs gotenberg | tail -20
   deploy/backup/deploy.sh logs worker | grep -i gotenberg
   ```

   Check: you see one of the messages in the table below.

2. Find the message, and apply its fix in `.env.prod`.

   | Message                                                                                                                                     | Cause                                                                                   | Fix                                                                                                                                                                                                     |
   | ------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
   | Gotenberg `[FATAL] starting api: waiting for modules readiness: context done while waiting for Chromium to be ready`, about 30 s after boot | An old compose file: Gotenberg's own default wait is 30 s.                              | `git pull`, then deploy again ([Deploy a version](#deploy-a-version)). The new default is 120 s.                                                                                                        |
   | The same `[FATAL]` line, about 120 s after boot                                                                                             | A slow host: Chromium needs longer than `GOTENBERG_API_START_TIMEOUT` (default `120s`). | Raise `GOTENBERG_CHROMIUM_START_TIMEOUT` (default `90s`) and `GOTENBERG_API_START_TIMEOUT`. The API value must be above the Chromium value and at most `270s` (see below). Check memory with `free -h`. |
   | Gotenberg `process first start: context deadline exceeded`, often followed by `browser start already in progress`                           | Chromium was slower to start than `GOTENBERG_CHROMIUM_START_TIMEOUT` (default `90s`).   | Raise `GOTENBERG_CHROMIUM_START_TIMEOUT`, keeping `GOTENBERG_API_START_TIMEOUT` above it.                                                                                                               |
   | Gotenberg 504 or `context deadline exceeded`; worker `pdf: gotenberg render failed: status 504`                                             | Gotenberg stopped a render that ran past `GOTENBERG_API_TIMEOUT` (default `90s`).       | Raise `GOTENBERG_API_TIMEOUT`.                                                                                                                                                                          |
   | Worker `pdf: post to gotenberg: ... context deadline exceeded`                                                                              | The worker gave up first: `PDF_TIMEOUT` (default `120s`).                               | Raise `PDF_TIMEOUT`.                                                                                                                                                                                    |
   | The job says "timed out" and there is no such line                                                                                          | The whole job ran over `REPORT_TIMEOUT` (default `5m`).                                 | Raise `REPORT_TIMEOUT` (stay under 30m).                                                                                                                                                                |

   Keep the order of the limits:

   ```text
   GOTENBERG_API_TIMEOUT  <  PDF_TIMEOUT,   PDF_TIMEOUT * 2 + 1s  <=  REPORT_TIMEOUT  <  30m
   GOTENBERG_CHROMIUM_START_TIMEOUT  <  GOTENBERG_API_START_TIMEOUT  <=  270s
   ```

   Keep the API start limit at 270 s or less, so the API is up before the Gotenberg health check (150 s start period, then 5 tries 30 s apart) marks the container unhealthy. For renders that take about 2 minutes, use `GOTENBERG_API_TIMEOUT=3m`, `PDF_TIMEOUT=4m`, `REPORT_TIMEOUT=10m`. What each variable does: [PDF timeout settings](deploy-reference.md#pdf-timeout-settings).

3. Recreate Gotenberg and the worker.

   ```sh
   deploy/backup/deploy.sh up -d gotenberg worker
   ```

   Check: `deploy/backup/deploy.sh exec gotenberg env | grep START_TIMEOUT` shows the new values, and `deploy/backup/deploy.sh ps gotenberg` shows it healthy.

4. Make a new report.

   Check: it finishes.

On a dev machine, set the same variables in `deploy/compose/.env` and run `docker compose -f deploy/compose/compose.yaml up -d gotenberg`.

## Restore and backups

Backups, the restore procedure and the automatic restore check are in [restore.md](restore.md).
