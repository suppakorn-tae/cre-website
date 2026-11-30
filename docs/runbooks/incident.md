# Incident runbook: security events in production

What to do on the server when something may have gone wrong: a stolen
account, a misused admin account, a leaked secret, a vulnerable dependency
or exposed data. It covers the technical steps only. Who is on call, who
decides, and who talks to users or the authorities is not set in this
repository; the team agrees that outside it.

Run every command on the server, from the repository root, with the
production env loaded:

```sh
export ENV_FILE=.env.prod COMPOSE_EXTRA=compose.prod.yaml
```

Database commands use the schema owner, as in
[Database roles](deploy-reference.md#database-roles). Change `cre_owner` and `cre` if
you changed `POSTGRES_USER` or `POSTGRES_DB`.

## 1. Open a record

Open a Linear issue for the incident before you change anything. Write down,
with times in UTC: who noticed what, and every step below as you take it.
Keep secrets and personal data out of the issue; name accounts by id or
pseudonym, never by e-mail.

## 2. Save the evidence first

Production containers log to the host journal, which keeps them after a
container is recreated, for the retention set in
[Logs](deploy-reference.md#logs) (90 days by default). If logs are shipped, the log
host has a copy the app host cannot change. Still save a copy for the
incident record before any restart, redeploy or roll back:

```sh
mkdir -p ~/incident && chmod 700 ~/incident
deploy/backup/deploy.sh logs --no-color --timestamps api worker web caddy \
  > ~/incident/logs-$(date -u +%Y%m%dT%H%MZ).txt
# Everything the app's containers wrote since a time, also from removed ones:
journalctl -o json --since '2026-11-28 00:00 UTC' -t cre.cre-api-1 -t cre.cre-worker-1 \
  -t cre.cre-web-1 -t cre.cre-caddy-1 > ~/incident/journal.json
```

Save the admin actions since a start time (the audit log is append-only for
the app, so this is what the admins really did):

```sh
deploy/backup/deploy.sh exec -T db psql -U cre_owner -d cre -c \
  "\copy (SELECT * FROM audit_log WHERE occurred_at >= '2026-11-28T00:00Z' ORDER BY id) TO STDOUT WITH CSV HEADER" \
  > ~/incident/audit.csv
```

* Every api log line and every error body carries a `request_id`. A user's
  report that shows one finds the request with
  `grep '"request_id":"<id>"' ~/incident/logs-*.txt`; the audit row of an
  admin action has the same `request_id`.
* `client_ip` in the request log is the address Caddy saw.
* `.env.digests.log` shows which version ran at what time.
* Copy `~/incident` off the server to the team's storage; it holds personal
  data (IP addresses), so delete the server copy when the incident is closed.

## 3. Contain

Pick the rows that fit. Each one ends the attacker's access without waiting
for a release.

| What happened | Do this | Effect |
| --- | --- | --- |
| A user's account is taken over | An admin deactivates it in the admin user list (`/admin/users`). Once the owner has proved who they are, reactivate it and ask them to reset the password. | Deactivate raises the session version: every session of that account gets 401 within the 30 s session cache. |
| An admin account is misused | Another admin deactivates it or changes its role to user. If it is the only active admin, first promote a trusted account: `deploy/backup/deploy.sh exec -T db psql -U cre_owner -d cre -c "UPDATE account SET role = 'admin' WHERE id = '<account id>'"`. This change is not in the audit log, so write it in the incident issue. | As above. Read its actions in `audit.csv`. |
| Sessions in general cannot be trusted (for example a leaked `SESSION_SECRET`) | Put a new `SESSION_SECRET` in `.env.prod` (`openssl rand -hex 32`), run `bash deploy/init-env.sh --check .env.prod`, then `deploy/backup/deploy.sh up -d api`. | Every token signed with the old secret is refused: all users are logged out. |
| A secret leaked | Rotate it with the table in [4. Rotate secrets](#4-rotate-secrets). | |
| A vulnerable dependency | Fix it within the time frames in [policies.md](../security/policies.md#dependency-remediation), cut a release and deploy it. If the code is reachable and no fix exists yet, mitigate (turn the feature off by config, block the route in Caddy) and record it in the issue. | |
| A bad release | [Roll back](deploy.md#roll-back). | |
| Data changed or deleted by mistake or by an attacker | Restore to a separate instance and copy the rows back: [Scenario B](restore.md#scenario-b-undo-a-mistake-pitr-to-a-separate-instance). | Production is not rolled back as a whole. |

## 4. Rotate secrets

After each change, run `bash deploy/init-env.sh --check .env.prod`, then
`deploy/backup/deploy.sh up -d`, then the health check in
[What upgrade.sh does, by hand](deploy-reference.md#what-upgradesh-does-by-hand) step 6. Update the team secret store.
Always go through `deploy.sh`: secrets reach the containers as files, and
plain `docker compose up -d` does not notice that a file's content changed.
`deploy.sh` labels each service with a hash of its own secrets, so `up -d`
recreates exactly the services whose secrets changed.

| Secret | Where to make a new one | Notes |
| --- | --- | --- |
| `SESSION_SECRET` | `openssl rand -hex 32` | Logs every user out. |
| `APP_DB_PASSWORD` | `openssl rand -hex 24`, set in both `APP_DB_PASSWORD` and `DATABASE_URL` | `migrate` sets it on the `cre_app` role at start ([Database roles](deploy-reference.md#database-roles)). |
| `POSTGRES_PASSWORD` (`cre_owner`) | `openssl rand -hex 24`. First run `ALTER ROLE cre_owner PASSWORD '<new>'` with `deploy/backup/deploy.sh exec db psql -U cre_owner -d cre`, then put it in `POSTGRES_PASSWORD` and `MIGRATE_DATABASE_URL` | The postgres image reads `POSTGRES_PASSWORD` only when it creates an empty database, so changing the file alone does nothing. |
| `SMTP_PASSWORD` | Brevo, SMTP & API, SMTP tab: create a new key, delete the old one | |
| `GOOGLE_CLIENT_SECRET` | Google Cloud Console, Credentials, the OAuth client: add a secret, deploy, then delete the old one | |
| `BACKUP_S3_KEY` / `BACKUP_S3_SECRET` | The off-site bucket provider | Also check the bucket's access log for reads you did not make. |
| `S3_ACCESS_KEY` / `S3_SECRET_KEY` (the RustFS root key) | `openssl rand -hex 10` and `openssl rand -hex 20` | Only rustfs and `s3-init` use it; the app has its own `cre-app` user. `up -d` recreates rustfs with the new key, and the stored objects stay readable (tried on 29 Nov 2026). |
| Internal credentials (Valkey users, Gotenberg, RustFS `cre-app` and `cre-mirror`) | `deploy/backup/deploy.sh run --rm keys rotate` | Not in `.env.prod`. Then follow [Rotate the internal credentials](deploy-reference.md#rotate-the-internal-credentials). |
| `BACKUP_CIPHER_PASS` | Do not change it | Existing backups need it to restore. If it leaked together with bucket access, treat the backups as exposed data (step 5) and rotate the bucket keys. |

## 5. If personal data was exposed

The data the app holds about a person is small: e-mail, optional
organisation, Google account id, the IP addresses in logs and the audit log,
and their projects and assessments (see
[Data placement](../specs/architecture/cre-architecture-decisions.md#data-placement)).

* List the accounts affected, by id, and what of theirs was exposed.
* The Thai PDPA asks the data controller to tell the regulator within 72 hours
  of becoming aware of a breach that is likely to put people at risk, and to
  tell the people affected when the risk is high. Whether that applies, and
  who does it, is the controller's decision; give them the facts from step 2
  at once.

## 6. Close and learn

* Restore what you turned off, and confirm with the checks in
  [Deploy a version](deploy.md#deploy-a-version).
* In the incident issue write: the timeline, the cause, what was exposed or
  changed, the fix (with its PR), and what changes so it does not happen
  again: a test, a CI check, a rule in [policies.md](../security/policies.md)
  or a step in a runbook. Make those changes in their own issues.
* Delete the server copy of `~/incident`.
