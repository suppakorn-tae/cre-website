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

1. Provision the host, restore `.env` from the secret store, check out the repo.
2. Start everything except the app.

   ```sh
   deploy/backup/deploy.sh up -d valkey rustfs s3-init gotenberg
   ```

   This also runs `keys`, which makes new internal passwords on an empty host, and `s3-init`, which makes the bucket and its users again.

3. Restore into the (empty) `pgdata` volume with a one-off container. `db` is not started yet. The `backup` service mounts `pgdata` read only, so use `docker run` with the volume read-write. Build the image first with `deploy/backup/deploy.sh build backup`.

   ```sh
   docker run --rm --env-file .env --network cre_egress-net \
     -v cre_pgdata:/var/lib/postgresql \
     --entrypoint sh cre-pgbackrest:local -c '
       /opt/backup/render-config.sh /etc/pgbackrest/pgbackrest.conf &&
       chown -R postgres:postgres /etc/pgbackrest &&
       gosu postgres pgbackrest --stanza=cre --repo=1 \
         --pg1-path=/var/lib/postgresql/19/docker --delta restore'
   ```

   The default restore replays WAL to the end of the archive. The off-site endpoint must be reachable from this container. Use `--network <project>_egress-net` (replace `cre` with your Compose project name), or any network that reaches the endpoint.

4. Start `backup` first, without its dependencies. `db` replays WAL through `backup` (`archive-get`), and `backup` normally waits for a healthy `db`, so a plain `up -d` deadlocks.

   ```sh
   deploy/backup/deploy.sh up -d --no-deps backup
   deploy/backup/deploy.sh up -d
   ```

   PostgreSQL replays WAL and opens.

   Check: `select pg_is_in_recovery();` returns `f`.

5. Restore `reports/` if the RustFS volume is lost (see [Reports](#reports-reports)).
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

To restore, run this from a host that can reach both buckets.

```sh
rclone copy "DST:<BACKUP_S3_BUCKET>/reports-mirror" "SRC:<S3_BUCKET>/reports"
```

`DST` and `SRC` are defined by `RCLONE_CONFIG_*` env variables as in `deploy/backup/reports-mirror.sh` (swap source and destination).

Check: the files are back in the `reports/` prefix of the app bucket.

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
