# Restore runbook: PostgreSQL and reports

Back up the database and the reports, check the backups, and bring data back after a loss or a mistake.
Targets: RPO 5 minutes, RTO 4 hours. They apply only when `BACKUP_ENABLED=true`.
Spec: Architecture v2.3 AD-26 (Backup and recovery), Database Design v1.1 section 8.
Production deploys are in [deploy.md](deploy.md). Security events are in [incident.md](incident.md).

## Start here

| I want to                                      | Go to                                                                |
| ---------------------------------------------- | -------------------------------------------------------------------- |
| Know what is backed up, and when               | [What is protected](#what-is-protected)                              |
| Turn backups on or off                         | [Enable, disable, switch](#enable-disable-switch)                    |
| See that backups are healthy                   | [Health checks](#health-checks)                                      |
| Recover after losing the database host         | [Scenario A](#scenario-a-lose-the-database-host-restore-to-latest)   |
| Undo a mistake without rolling production back | [Scenario B](#scenario-b-undo-a-mistake-pitr-to-a-separate-instance) |
| Test that a restore works                      | [Scenario C](#scenario-c-restore-check-and-drill)                    |
| Get report PDFs back                           | [Reports](#reports-reports)                                          |
| Fix an error                                   | [Troubleshooting](#troubleshooting)                                  |
| Look up the `BACKUP_*` variables               | [Variables](#variables-env)                                          |

```mermaid
flowchart TD
    q(["What happened?"]) --> a{"Is the database<br/>host or volume lost?"}
    a -- "yes" --> A["Scenario A<br/>restore to latest"]
    a -- "no" --> b{"Was data changed<br/>or deleted by mistake?"}
    b -- "yes" --> B["Scenario B<br/>PITR to a separate instance,<br/>copy rows back"]
    b -- "no" --> c{"Do you only want to<br/>know a restore works?"}
    c -- "yes" --> C["Scenario C<br/>restore check and drill"]
    c -- "no" --> t["Troubleshooting"]
    A --> r{"RustFS volume<br/>lost too?"}
    r -- "yes" --> rep["Restore reports/"]
```

Run every command on the server, from the repository root.

## What is protected

| Store                                      | How                        | Where                                                                           |
| ------------------------------------------ | -------------------------- | ------------------------------------------------------------------------------- |
| PostgreSQL                                 | pgBackRest, WAL every 60 s | repo1 (rolling) and repo2 (monthly, object lock)                                |
| RustFS `reports/`                          | nightly 03:00 copy         | `<BACKUP_S3_BUCKET>/reports-mirror/`                                            |
| RustFS `exports/`, Valkey                  | not backed up              | re-run the export; users log in again                                           |
| `.env`, backup cipher passphrase           | team secret store          | never next to the backups                                                       |
| `keys` volume (internal service passwords) | not backed up, on purpose  | the next `up` makes new ones, and `s3-init` gives the RustFS users the new keys |

Schedule (Asia/Bangkok):

- Full backup on Sunday 02:00, differential on the other days at 02:00.
- On the first Sunday of the month, also a full backup into repo2.
- Repo1 keeps 5 full backups plus all WAL between them. Repo2 keeps 12.
- A restore check of the newest backup runs on the 15th at 04:00.

Without `BACKUP_CIPHER_PASS` no backup can be read. Keep it outside the server.

## Enable, disable, switch

1. Set `BACKUP_ENABLED` and the `BACKUP_*` variables in `.env` (see [Variables](#variables-env)).
2. Run the wrapper.

   ```sh
   deploy/backup/deploy.sh up -d
   ```

   The wrapper sets the `backup` profile and `archive_mode` together and runs preflight. Preflight fails with a clear message if the profile and `archive_mode` disagree (profile on with archiving off, or the reverse).

3. Expect a short pause. `archive_mode` needs a PostgreSQL restart, so the wrapper recreates `db` and writes pause for a few seconds.
4. Wait for the first start. It takes a full backup and a restore check automatically. PITR history starts at that full backup; nothing earlier can be recovered.

   ```sh
   deploy/backup/deploy.sh logs backup | grep -E "restore check|check"
   ```

   Check: the log shows the full backup and the restore check finishing.

To disable, set `BACKUP_ENABLED` off and run `deploy/backup/deploy.sh up -d` again. Existing off-site backups stay under their retention, but nothing new is protected and no RPO or RTO is promised.

## Health checks

```sh
deploy/backup/deploy.sh exec backup gosu postgres pgbackrest --stanza=cre info
deploy/backup/deploy.sh exec backup gosu postgres pgbackrest --stanza=cre check
deploy/backup/deploy.sh exec backup busybox wget -qO- http://127.0.0.1:9099/cgi-bin/metrics
```

Check: `info` lists the backups, `check` ends without an error, and the metrics show the values below.

The backup container serves these metrics on 127.0.0.1:9099. Other containers cannot reach them.

| Metric                           | Alert when          |
| -------------------------------- | ------------------- |
| `backup_enabled`                 |                     |
| `backup_last_wal_age_seconds`    | over 600 s          |
| `backup_last_backup_age_seconds` | over 93600 s (26 h) |
| `backup_check_ok`                | 0                   |

A value of `-1` means never.

## Scenario A: lose the database host (restore to latest)

Goal: every change up to the failure, including account deletions.

1. Provision the host, restore `.env` (on a production host `.env.prod`) from the secret store, check out the repo. Put `IMAGE_TAG` in the env file (a release version such as `v1.4.0`).

   On a production host leave `ENV_FILE` unset. With only `.env.prod` present, `deploy.sh` uses it and adds `compose.prod.yaml` by itself. If you set `ENV_FILE=.env.prod`, set `COMPOSE_EXTRA=compose.prod.yaml` too. Without that overlay Compose builds the app images from source instead of pulling them. Then pull them:

   ```sh
   deploy/backup/deploy.sh pull
   ```

2. Start everything except the app.

   ```sh
   deploy/backup/deploy.sh up -d valkey rustfs s3-init gotenberg
   ```

   This also runs `keys`, which makes new internal passwords on an empty host, and `s3-init`, which makes the bucket and its users again.

   None of these services is on `egress-net`, so Compose has not made it yet. Step 3 needs it. Create it, and the volumes, without starting anything.

   ```sh
   deploy/backup/deploy.sh up --no-start --no-deps backup
   ```

   Check: `docker network ls` lists `cre_egress-net` (`<project>_egress-net`).

3. Restore into the (empty) `pgdata` volume with a one-off container. Use the same env file as in step 1 (`--env-file .env.prod` on a production host). `docker run` keeps quotes in `KEY="value"` as part of the value, so remove them from that file first. `db` is not started yet. The `backup` service mounts `pgdata` read only, so use `docker run` with the volume read-write. Build the image first with `deploy/backup/deploy.sh build backup`.

   ```sh
   docker run --rm --env-file .env.prod --network cre_egress-net \
     -v cre_pgdata:/var/lib/postgresql \
     --entrypoint sh cre-pgbackrest:local -c '
       /opt/backup/render-config.sh /etc/pgbackrest/pgbackrest.conf &&
       chown -R postgres:postgres /etc/pgbackrest &&
       gosu postgres pgbackrest --stanza=cre --repo=1 \
         --pg1-path=/var/lib/postgresql/19/docker --delta restore'
   ```

   The default restore replays WAL to the end of the archive. The off-site endpoint must be reachable from this container. Use `--network <project>_egress-net` (replace `cre` with your Compose project name), or any network that reaches the endpoint.

4. Start `backup` first, without its dependencies. `db` replays WAL through `backup` (`archive-get`), and `backup` normally waits for a healthy `db`, so a plain `up -d` deadlocks. Then start `db` alone.

   ```sh
   deploy/backup/deploy.sh up -d --no-deps backup
   deploy/backup/deploy.sh up -d --no-deps db
   ```

   Wait until replay ends. `db` reports healthy while it still replays, because it accepts read-only connections. If you run the full `up -d` now, `migrate` fails with `cannot execute INSERT in a read-only transaction` and `caddy` does not start.

   ```sh
   deploy/backup/deploy.sh exec db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select pg_is_in_recovery();"'
   ```

   Check: it prints `f`. While it prints `t`, follow the replay with `deploy/backup/deploy.sh logs --tail 5 db`. Each `restored log file` line is one WAL file. The end is the `max` of `wal archive min/max` in `deploy/backup/deploy.sh exec backup gosu postgres pgbackrest --stanza=cre info`. A WAL file name has 24 hex digits: timeline (8), log (8) and segment (8). Count a file as log × 256 + the last two digits, for example `000000010000001F00000006` is 0x1F × 256 + 0x06 = 7942. Replay ran at about 3 files per second in a drill, so 2,700 files took about 15 minutes.

   Then start everything else.

   ```sh
   deploy/backup/deploy.sh up -d
   ```

   Check: `deploy/backup/deploy.sh ps` shows `migrate` as `Exited (0)` and the other services `Up` or `healthy`.

5. Restore `reports/` if the RustFS volume is lost (see [Reports](#reports-reports)). This is optional: a report whose file is missing is rendered again when the user opens it.
6. A new timeline starts. Run `pgbackrest check`, then take a new full backup.

   ```sh
   deploy/backup/deploy.sh exec backup gosu postgres pgbackrest --stanza=cre --type=full backup
   ```

   Check: `pgbackrest check` ends without an error and `info` lists the new full backup.

7. Record the elapsed time. That is the real RTO.

If repo1 is lost or unreadable, use `--repo=2` (latest monthly full; recovers to the end of the WAL archived into repo2).

## Scenario B: undo a mistake (PITR to a separate instance)

Production is never rolled back as a whole, as that would also undo later work and later account deletions. Restore to just before the mistake in a separate instance and copy the affected rows back.

1. Pick the target time in UTC, just before the mistake, for example `2026-11-24 03:14:00+00`.
2. Restore into a scratch volume with a throwaway container. It reads the repository directly and publishes nothing.

   ```sh
   docker volume create pitr-data
   docker run --rm --env-file .env --network cre_egress-net \
     -v pitr-data:/var/lib/postgresql \
     --entrypoint sh cre-pgbackrest:local -c '
       /opt/backup/render-config.sh /etc/pgbackrest/pgbackrest.conf &&
       chown -R postgres:postgres /etc/pgbackrest &&
       gosu postgres pgbackrest --stanza=cre --repo=1 \
         --pg1-path=/var/lib/postgresql/19/docker --delta \
         --type=time "--target=2026-11-24 03:14:00+00" \
         --target-action=promote restore'
   ```

3. Start it on another port with archiving off, so it cannot write into the production repository. It needs the same `.env` and a network that reaches the off-site endpoint, because recovery to the target reads WAL from the repository (`restore_command`). It also needs a rendered `pgbackrest.conf`.

   ```sh
   docker run -d --name pitr --env-file .env --network cre_egress-net \
     -v pitr-data:/var/lib/postgresql \
     -p 127.0.0.1:55432:5432 --entrypoint sh cre-pgbackrest:local -c '
       /opt/backup/render-config.sh /etc/pgbackrest/pgbackrest.conf &&
       chown -R postgres:postgres /etc/pgbackrest &&
       exec gosu postgres postgres -c archive_mode=off \
         -c unix_socket_directories=/tmp'
   ```

   The target must lie before the last archived transaction. Otherwise recovery stops with `recovery ended before configured recovery target was reached`.

4. Inspect and export the rows, then load them into production with `psql` or `COPY` inside a transaction, reviewed by a second person.

   ```sh
   psql -h 127.0.0.1 -p 55432 -U "$POSTGRES_USER" "$POSTGRES_DB"
   ```

   Check: the rows you copy back match what the instance shows, and a second person has reviewed the transaction.

5. Clean up.

   ```sh
   docker rm -f pitr && docker volume rm pitr-data
   ```

If the PITR target is earlier than the oldest backup in repo1 (about 5 weeks), use `--repo=2` and a monthly full.

## Scenario C: restore check and drill

The automatic check restores the newest repo1 backup into `/scratch` on the backup container, starts it on a private socket, runs smoke queries and deletes it. It runs after the first full backup and on the 15th at 04:00.

1. Run it by hand when you want.

   ```sh
   deploy/backup/deploy.sh exec backup gosu postgres /opt/backup/restore-check.sh
   ```

   Needs free space in the `backup-scratch` volume of about the database size.

   Check: the script ends without an error.

2. Once a quarter, run [Scenario A](#scenario-a-lose-the-database-host-restore-to-latest) on a spare host and write down the time.

## Reports (`reports/`)

Files are copied nightly to `<BACKUP_S3_BUCKET>/reports-mirror/` with rclone `copy`. A deletion in the app does not delete the off-site copy. `exports/` is never copied.

Since v0.1.8 a report whose file is missing is rendered again from the stored results when the user opens it, so a lost `reports/` prefix costs nothing but the render time. Restore it only to save that time.

To restore, copy the mirror into the app bucket. The `backup` container has only the read-only `cre-mirror` key, so the write needs the `cre-app` key from the `keys` volume (`s3-init/app_access_key` and `s3-init/app_secret_key`). RustFS uses TLS from the internal CA, which `backup` already trusts. Replace `cre` with your Compose project name.

```sh
deploy/backup/deploy.sh run --rm --no-deps -v cre_keys:/keys:ro --entrypoint sh backup -c '
set -eu
. /opt/backup/load-secrets.sh
export RCLONE_CONFIG_OFF_TYPE=s3 RCLONE_CONFIG_OFF_PROVIDER=Other \
  RCLONE_CONFIG_OFF_ENDPOINT="$BACKUP_S3_ENDPOINT" RCLONE_CONFIG_OFF_REGION="$BACKUP_S3_REGION" \
  RCLONE_CONFIG_OFF_ACCESS_KEY_ID="$BACKUP_S3_KEY" RCLONE_CONFIG_OFF_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET" \
  RCLONE_CONFIG_OFF_FORCE_PATH_STYLE=true \
  RCLONE_CONFIG_APP_TYPE=s3 RCLONE_CONFIG_APP_PROVIDER=Other \
  RCLONE_CONFIG_APP_ENDPOINT="$S3_ENDPOINT" \
  RCLONE_CONFIG_APP_ACCESS_KEY_ID="$(cat /keys/s3-init/app_access_key)" \
  RCLONE_CONFIG_APP_SECRET_ACCESS_KEY="$(cat /keys/s3-init/app_secret_key)" \
  RCLONE_CONFIG_APP_FORCE_PATH_STYLE=true
rclone copy "OFF:${BACKUP_S3_BUCKET}/reports-mirror" "APP:${S3_BUCKET}/reports" --stats-one-line -v
'
```

`OFF` is the off-site mirror and `APP` is RustFS (not the `SRC` and `DST` of `deploy/backup/reports-mirror.sh`). Add `--dry-run` to rclone first to see what it would copy. `rclone copy` never deletes, so running it twice is safe.

Check: `rclone size "APP:${S3_BUCKET}/reports"` in the same container matches `rclone size "OFF:${BACKUP_S3_BUCKET}/reports-mirror"`. An empty mirror on a new host is normal if the nightly 03:00 copy has not run yet (`/var/lib/backup/reports_mirror_last_success` is missing).

## Deleted accounts

An anonymised e-mail can remain in backups up to 5 weeks (12 months in monthly copies). Backups are never used to bring erased data back into production. After any restore to an older time, re-apply the account deletions made since the restore point.

## Troubleshooting

| Symptom                                                        | Cause and fix                                                                                                              |
| -------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `pgbackrest check` fails right after enabling                  | db not restarted with `archive_mode=on`; run via `deploy.sh up -d`, then `show archive_mode;`                              |
| WAL age grows, `pg_wal` fills                                  | backup container down or repo unreachable; archiving retries and WAL accumulates. Fix the repo or restore `backup` quickly |
| Preflight "mismatch"                                           | fix `.env`; do not set `COMPOSE_PROFILES=backup` or `POSTGRES_ARCHIVE_MODE` by hand                                        |
| `repo2` expire fails                                           | object lock still active on old data; expected until the lock period ends                                                  |
| `unable to find backup` on restore                             | wrong `--repo`, or wrong `BACKUP_CIPHER_PASS`                                                                              |
| `recovery ended before configured recovery target was reached` | the PITR target is after the last archived transaction; pick an earlier time                                               |

## Variables (`.env`)

| Variable                                      | Meaning                                                                   |
| --------------------------------------------- | ------------------------------------------------------------------------- |
| `BACKUP_ENABLED`                              | Turns backups on or off                                                   |
| `BACKUP_S3_ENDPOINT`                          | Off-site endpoint. An off-site provider or region, never the app's RustFS |
| `BACKUP_S3_REGION`                            | Region of the off-site bucket                                             |
| `BACKUP_S3_BUCKET`                            | Off-site bucket                                                           |
| `BACKUP_S3_KEY`, `BACKUP_S3_SECRET`           | Keys of the off-site bucket                                               |
| `BACKUP_S3_PATH_STYLE`                        | Default true                                                              |
| `BACKUP_S3_VERIFY_TLS`                        | Default y                                                                 |
| `BACKUP_LOCK_S3_BUCKET`                       | Object-lock bucket with default retention of 12 months and versioning on  |
| `BACKUP_LOCK_S3_KEY`, `BACKUP_LOCK_S3_SECRET` | Optional, default to the main key                                         |
| `BACKUP_CIPHER_PASS`                          | At least 16 characters, kept in the secret store                          |
