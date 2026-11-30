# Dev runbook: run the app on your machine

Pick one way, follow its numbered steps, check each result, stop it when done.
Production is in [deploy.md](deploy.md).

## Start here

1. Do the [first-time setup](#first-time-setup) once per machine.
2. Pick a way from the table and follow its steps.
3. If a step fails, look up the message in [Troubleshooting](#troubleshooting).

```mermaid
flowchart TD
    begin(["What do you want to do?"]) --> q1{"Do you need<br/>the real api?"}
    q1 -- "No, UI only" --> mock["B. Web only with mocks<br/>no Docker"]
    q1 -- "Yes" --> q2{"What for?"}
    q2 -- "Click through the app" --> full["A. Full stack<br/>make up"]
    q2 -- "Debug Go code" --> host["C. Backend on the host<br/>infra in Docker"]
    q2 -- "Run the tests" --> q3{"Which tests?"}
    q3 -- "Full e2e with real api" --> e2e["D1. e2e stack"]
    q3 -- "UI smoke, no Docker" --> e2em["D2. e2e-mock"]
    q2 -- "Measure speed" --> load["E. Load test stack"]
```

| Way                                              | Use it for                  | Docker           | Needs `.env` |
| ------------------------------------------------ | --------------------------- | ---------------- | ------------ |
| [A. Full stack](#a-full-stack)                   | Everything, as users see it | Yes              | Yes          |
| [B. Web only with mocks](#b-web-only-with-mocks) | UI work                     | No               | No           |
| [C. Backend on the host](#c-backend-on-the-host) | Go debugging                | Yes (infra only) | Yes          |
| [D. Tests](#d-end-to-end-tests)                  | Playwright                  | D1 yes, D2 no    | No           |
| [E. Load test](#e-load-test)                     | Performance                 | Yes              | No           |

Ways A, C, D1 and E publish ports 80 and 443. Run one of them at a time.
Other tasks: [Local admin account](#local-admin-account), [Make targets](#make-targets), [Before you push](#before-you-push), [Reset the database](#reset-the-database).

## First-time setup

Goal: a machine that can run any way. Do it once.

Skip step 4 if you only use way B or D2. Skip step 6 if you only use way B, D or E.

1. Install Node from `.nvmrc` (24.22.3).

   ```sh
   nvm install
   ```

   Check: `node -v` prints `v24.22.3`.

2. Turn on corepack, so you get the pnpm version in `package.json`.

   ```sh
   corepack enable
   ```

   Check: `corepack pnpm -v` prints the version named in `package.json`.

3. Install Go 1.27 or newer ([go.dev/dl](https://go.dev/dl/)). `backend/go.mod` names the exact toolchain (`toolchain go1.27.4`); Go downloads it the first time you run a command in `backend/`.

   ```sh
   cd backend && go version && cd ..
   ```

   Check: it prints `go version go1.27.4` or the newer toolchain `go.mod` names.

4. Install Docker Engine 28 or newer with Compose 2.32 or newer. Older ones fail while they copy the secret files into the containers.

   ```sh
   sh deploy/check-docker.sh
   ```

   [`deploy/check-docker.sh`](../../deploy/check-docker.sh) reads both versions and stops if one is too old. `make up` runs it too.

   Check: it prints `check-docker: Docker Engine <v>, Compose <v>` and exits 0.

5. Install the packages from the repo root.

   ```sh
   corepack pnpm install --frozen-lockfile
   ```

   Check: it ends with `Done in ...` and no error.

6. Create the env file and give it a session secret. On macOS use `sed -i ''`.

   ```sh
   cp deploy/compose/.env.example deploy/compose/.env
   sed -i "s/^SESSION_SECRET=.*/SESSION_SECRET=$(openssl rand -hex 32)/" deploy/compose/.env
   ```

   Check: `grep -c '^SESSION_SECRET=.\{32,\}' deploy/compose/.env` prints `1`.

   Leave `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` empty: Google sign-in then answers 503. Never commit `.env`.

Done when: all checks above pass.

## A. Full stack

Goal: the whole app at <https://localhost>, as users see it.
Needs: [first-time setup](#first-time-setup), ports 80 and 443 free.

1. Start it. The first run builds the images and takes a few minutes.

   ```sh
   make up
   ```

   [`make up`](../../Makefile) runs three things in order: `sh deploy/check-docker.sh`, then `docker compose run --rm keys` (makes the internal passwords and TLS certificates), then `docker compose up -d --build`.

   Check: it ends with no error and the prompt returns.

2. Look at the services.

   ```sh
   docker compose -f deploy/compose/compose.yaml ps
   ```

   Check: every service is `healthy`. `keys`, `s3-init` and `migrate` are `exited (0)`: they are one-shot jobs.

3. Ask the api.

   ```sh
   curl -k https://localhost/api/v1/healthz
   ```

   Check: it answers HTTP 200.

4. Open <https://localhost> and accept the browser warning (Caddy signs `localhost` with its own local CA).

   Check: the sign-in page loads.

Done when: step 4 shows the app.

Stop: `make down`. Data stays in Docker volumes. For an empty database, see [Reset the database](#reset-the-database).

### Local admin account

Goal: an admin user on your local stack. There is no admin sign-up, so you sign up as a normal user and promote the account.
On a real deployment, use [`deploy/grant-admin.sh`](../../deploy/grant-admin.sh) instead ([Set up a new server](deploy.md#set-up-a-new-server)): it also writes the audit row.
Needs: way A running.

1. Sign up at <https://localhost> as, for example, `admin@example.com`.

   Check: the page asks for a one-time code.

2. Read the code from Mailpit. It is not published on the host, so ask from inside the network.

   ```sh
   docker compose -f deploy/compose/compose.yaml exec caddy \
     wget -qO- http://mailpit:8025/api/v1/messages
   ```

   Check: the newest message has the code in its `Subject`. Enter it.

3. Promote the account. Change `cre_owner` and `cre` if you changed `POSTGRES_USER` or `POSTGRES_DB`.

   ```sh
   docker compose -f deploy/compose/compose.yaml exec -T db psql -U cre_owner -d cre \
     -c "UPDATE account SET role = 'admin' WHERE email = 'admin@example.com'"
   ```

   Check: it prints `UPDATE 1`. (The e2e suite does the same in `e2e/global-setup.ts`.)

4. Sign in again and open <https://localhost/admin/users>.

   Check: the user list loads.

## B. Web only with mocks

Goal: work on the UI with no Docker and no api. The browser and the server both answer API calls from `web/src/mocks`.
Needs: Node and the packages only (setup steps 1, 2, 5).

1. Start the dev server from the repo root. Add `-p <port>` after `dev` if port 3000 is taken.

   ```sh
   NEXT_PUBLIC_API_MOCKS=1 corepack pnpm --dir web dev
   ```

   Check: `curl -s -o /dev/null -w '%{http_code}\n' http://localhost:3000/healthz` prints `200`.

2. Open <http://localhost:3000>.

   Check: you are signed in as a sample user.

3. For the admin area, stop the server (Ctrl+C) and start it with the admin role. An admin can open every page.

   ```sh
   NEXT_PUBLIC_API_MOCKS=1 CRE_MOCK_ROLE=admin corepack pnpm --dir web dev
   ```

   Check: <http://localhost:3000/admin/users> loads.

Stop: Ctrl+C.

Mock mode skips the sign-in check, so a production build or server refuses to start with `NEXT_PUBLIC_API_MOCKS=1`.

## C. Backend on the host

Goal: run or debug the Go api and worker with your own tools, with the infra in Docker.
Needs: [first-time setup](#first-time-setup), Go, and ports 80, 443, 5432, 6379, 9000, 3000, 1025, 8025 and 4000 free.

> [!WARNING]
> **Untested end to end.** The steps come from the compose files and the Go config code. The override file was checked with `docker compose config`, but nobody has run the whole way. If a step fails, fix this section and tell the team.

Compose does not publish the database and the other infra (`private-net` is internal), so you add the ports with a small override file. Keep one shell for steps 2 to 5; step 6 and 7 need their own shells.

1. Write the override file once. It publishes the infra on `127.0.0.1` and lets the `caddy` and `web` containers find your host api through the name `api`.

   ```sh
   cat > /tmp/cre-host.yaml <<'EOF'
   services:
     db:
       ports: ["127.0.0.1:5432:5432"]
       networks: [private-net, public-net]
     valkey:
       ports: ["127.0.0.1:6379:6379"]
       networks: [private-net, public-net]
     rustfs:
       ports: ["127.0.0.1:9000:9000"]
       networks: [private-net, public-net]
     gotenberg:
       ports: ["127.0.0.1:3000:3000"]
       networks: [private-net, public-net]
     mailpit:
       ports: ["127.0.0.1:1025:1025", "127.0.0.1:8025:8025"]
       networks: [private-net, public-net]
     caddy:
       extra_hosts: ["api:host-gateway"]
     web:
       extra_hosts: ["api:host-gateway"]
       networks: [private-net, public-net]
   EOF
   ```

   Check: `docker compose -f deploy/compose/compose.yaml -f /tmp/cre-host.yaml config -q` prints no error.

2. Make the internal credentials first. Compose does not do this for you here (`make up` does).

   ```sh
   DC="docker compose -f deploy/compose/compose.yaml -f /tmp/cre-host.yaml"
   $DC run --rm keys
   ```

   Check: it exits 0.

3. Start the infra and the web container (not the api container), then Caddy without its dependencies.

   ```sh
   $DC up -d --build db valkey rustfs s3-init gotenberg mailpit web
   $DC up -d --no-deps caddy
   ```

   Check: `$DC ps` shows `db`, `valkey`, `rustfs`, `gotenberg`, `mailpit` and `web` healthy, and `s3-init` exited (0).

4. Let the host reach the infra by its service names. Every connection between services is TLS, checked against the internal CA and the service name (see [Internal TLS](deploy-reference.md#internal-tls)). Add this line to `/etc/hosts` once:

   ```text
   127.0.0.1 db valkey rustfs gotenberg
   ```

   Check: `getent hosts db` prints `127.0.0.1`.

5. Load the env file, copy the CA and the api certificate out of the `keys` volume, and set the variables for the api. Use bash. The passwords and the `cre-app` user are the ones the stack made (see [Where secrets live](deploy-reference.md#where-secrets-live)).

   ```sh
   set -a; . deploy/compose/.env; set +a
   key() { $DC run --rm --no-deps -T --entrypoint cat keys "/keys/$1"; }
   mkdir -p /tmp/cre-tls/ca && chmod 700 /tmp/cre-tls
   key api/ca/ca.crt >/tmp/cre-tls/ca/ca.crt
   key api/tls/tls.crt >/tmp/cre-tls/tls.crt && key api/tls/tls.key >/tmp/cre-tls/tls.key
   export SSL_CERT_DIR=/tmp/cre-tls/ca PGSSLMODE=verify-full PGSSLROOTCERT=/tmp/cre-tls/ca/ca.crt
   export VALKEY_ADDR=valkey:6379 VALKEY_TLS=true S3_ENDPOINT=https://rustfs:9000
   export GOTENBERG_URL=https://gotenberg:3000 SMTP_HOST=localhost SMTP_PORT=1025
   export S3_ACCESS_KEY=$(key api/s3_access_key) S3_SECRET_KEY=$(key api/s3_secret_key)
   export VALKEY_USERNAME=api VALKEY_PASSWORD=$(key api/valkey_password)
   export TLS_CERT_FILE=/tmp/cre-tls/tls.crt TLS_KEY_FILE=/tmp/cre-tls/tls.key
   ```

   Check: `openssl x509 -in /tmp/cre-tls/tls.crt -noout -subject` prints a subject. The api then serves TLS, as Caddy expects.

6. Apply the migrations and seed data. `migrate` reads `DATABASE_URL`, so give it the owner URL. It also sets the `cre_app` password from `APP_DB_PASSWORD`, which step 5 loaded.

   ```sh
   (cd backend && DATABASE_URL=$MIGRATE_DATABASE_URL go run ./cmd/migrate up)
   ```

   Check: it exits 0.

7. Run the api (this shell).

   ```sh
   cd backend && go run ./cmd/api
   ```

   Check: <https://localhost/api/v1/healthz> answers 200 (`curl -k`), and `curl --cacert /tmp/cre-tls/ca/ca.crt --resolve api:4000:127.0.0.1 https://api:4000/healthz` answers 200.

8. Run the worker (needed for PDF reports and exports). In a second shell, repeat step 5, then replace the Valkey user, add the Gotenberg password and drop the TLS files.

   ```sh
   export VALKEY_USERNAME=worker VALKEY_PASSWORD=$(key worker/valkey_password)
   export GOTENBERG_USERNAME=cre GOTENBERG_PASSWORD=$(key worker/gotenberg_password)
   unset TLS_CERT_FILE TLS_KEY_FILE
   cd backend && go run ./cmd/worker
   ```

   Check: it keeps running with no error in its log.

Done when: <https://localhost> works as in way A. OTP mail is at <http://localhost:8025>.

Stop: Ctrl+C in both shells, then `$DC down` and `rm -rf /tmp/cre-tls`.
The host api listens on all interfaces (`HTTP_ADDR` defaults to `:4000`). If Caddy cannot reach it, check your host firewall for port 4000 from the Docker bridge.

## D. End-to-end tests

### D1. e2e stack (real api)

Goal: run Playwright against the full stack with the real api.
Needs: Docker, ports 80 and 443 free (stop way A first). The stack has its own throw-away secrets (`e2e/compose.env`, project `cre-e2e`). It does not use your `.env`.

1. Install Playwright's browser.

   ```sh
   corepack pnpm --dir e2e exec playwright install chromium
   ```

   Check: it exits 0.

2. Start the stack.

   ```sh
   corepack pnpm --dir e2e run stack:up
   ```

   [`e2e/scripts/stack.sh up`](../../e2e/scripts/stack.sh) runs `check-docker.sh`, `docker compose run --rm keys`, then `docker compose up -d --build --wait --wait-timeout 600` with the test overlay.

   Check: it waits until every service is healthy and exits 0.

3. Run the tests.

   ```sh
   corepack pnpm --dir e2e test
   ```

   Check: the run ends with `N passed`.

4. Stop the stack. It also removes the e2e volumes.

   ```sh
   corepack pnpm --dir e2e run stack:down
   ```

   Check: it exits 0.

#### OWASP ZAP scan (passive)

Goal: scan the running e2e stack without attacking it.
Needs: the e2e stack up (D1 step 2), Docker, `python3`, Playwright's browser (the signed-in scan signs in with it). The first run pulls the ZAP image (`zaproxy/zap-stable`).

1. Run the scan from the repo root.

   ```sh
   corepack pnpm --dir e2e run zap
   ```

   [`e2e/zap/scan.sh`](../../e2e/zap/scan.sh) runs the baseline scan on the public pages, again signed in as the e2e user, and `zap-api-scan` on `contracts/openapi` in safe mode. It never runs `zap-full-scan`.

   Check: it exits 0 (it fails on any medium or high alert). The HTML and JSON reports are in `e2e/zap/out/`.

- `e2e/zap/rules.tsv` sets the level per rule. Every IGNORE has a reason.
- `ZAP_AUTH=0` skips the signed-in scans.
- CI runs the same script nightly and on changes to the Caddyfile, `web/src/proxy.ts` or `backend/internal/http/middleware/` (job `zap` in `ci-e2e.yml`).

### D2. e2e-mock (no Docker)

Goal: run Playwright against the mock UI.
Needs: Node and Playwright's browser. Playwright starts its own mock dev server (admin role) on `E2E_MOCK_PORT` (default 3100) and stops it at the end.

1. Install Playwright's browser (once).

   ```sh
   corepack pnpm --dir e2e exec playwright install chromium
   ```

   Check: it exits 0.

2. Run the tests.

   ```sh
   E2E_MOCK_PORT=3100 corepack pnpm --dir e2e test:mock
   ```

   Check: the run ends with `N passed`.

Options: add `--workers=1` on a busy machine, `--project=desktop` for one viewport, or a spec path such as `mock/pages.spec.ts` for one file.

## E. Load test

Goal: measure speed with k6.
Needs: Docker only, ports 80 and 443 free. [`loadtest/run.sh`](../../loadtest/run.sh) builds its own stack (project `cre-loadtest`) with two api replicas and seeds 500 users, 10 projects each, 5 versions each.

1. Build, start and seed the stack.

   ```sh
   loadtest/run.sh up
   ```

   Check: it exits 0.

2. Run k6 for 3 minutes. Use `DURATION=1m` for a short run.

   ```sh
   loadtest/run.sh test
   ```

   Check: the k6 summary shows every threshold passed. Results so far: [`loadtest/RESULTS.md`](../../loadtest/RESULTS.md).

3. Stop it. This deletes the volumes, the locally built images (`--rmi local`) and the k6 image.

   ```sh
   loadtest/run.sh down
   ```

   Check: it exits 0.

## Make targets

Run them from the repo root.

| Command                               | What it does                                                                         |
| ------------------------------------- | ------------------------------------------------------------------------------------ |
| `make up` / `make down`               | Start or stop the stack                                                              |
| `make gen`                            | Regenerate the OpenAPI bundle, Go server, sqlc code, TypeScript types and MSW worker |
| `make lint`                           | Spectral, golangci-lint, ESLint and the i18n check                                   |
| `make test`                           | Backend and web tests (testcontainers, so Docker must be running)                    |
| `make test-backend` / `make test-web` | One side only                                                                        |
| `make build`                          | Build backend and web                                                                |

End-to-end tests (Playwright) and the load test (k6) are ways [D](#d-end-to-end-tests) and [E](#e-load-test). CI runs e2e nightly and on every pull request that changes `backend/`, `web/`, `contracts/` or `e2e/` ([CI runbook](ci.md#ci-e2eyml)). The latest load test numbers are in [`loadtest/RESULTS.md`](../../loadtest/RESULTS.md).

## Before you push

Goal: the same checks CI runs.

```sh
make gen lint test
```

Check: all three finish with no error and `git status` shows no unexpected change.

- `make gen` regenerates the OpenAPI bundle, Go server, sqlc code, TypeScript types and the MSW worker. Generated code is committed, and CI fails when it is stale.
- `make lint` also runs `gosec` (inside golangci-lint) and `govulncheck`, so it needs network access the first time.
  - Fix a gosec finding. For a true false positive add `//nolint:gosec // <reason>` on that line, never without a reason.
  - govulncheck fails only on a vulnerability your code can reach. Bump the module (`go get <module>@<fixed>`, `go mod tidy`) and say so in the PR.
- `make test` runs the backend tests with testcontainers, so Docker must run. Web only: `make test-web`.

## Reset the database

Goal: start with an empty local database. This **deletes all local data**.
Use it when `db` keeps restarting after a pull: PostgreSQL 19 does not read data made by an older major version (16).

1. Stop the stack.

   ```sh
   make down
   ```

2. Find the volume. The name is `<project>_pgdata`, usually `cre_pgdata`.

   ```sh
   docker volume ls | grep pgdata
   ```

3. Delete it.

   ```sh
   docker volume rm cre_pgdata
   ```

4. Start again.

   ```sh
   make up
   ```

   Check: `docker compose -f deploy/compose/compose.yaml ps` shows `db` healthy and `migrate` exited (0).

The e2e and load test stacks need no reset: their `down` removes their volumes.

## Troubleshooting

Find the message, read the cause, apply the fix. Logs: `docker compose -f deploy/compose/compose.yaml logs <service>`.

| Symptom or exact message                                                                                 | Cause                                                                                                                                                                                  | Fix                                                                                                                                                                                                                                                               |
| -------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cannot access path ... cre_keys/_data/rustfs` (any `.../cre_keys/_data/<service>`)                      | The `keys` job has not made the folders yet. Docker checks each keys-volume subpath when it creates a container.                                                                       | Use `make up`, which runs `keys` first. By hand: `docker compose -f deploy/compose/compose.yaml run --rm keys`, then start again.                                                                                                                                 |
| `getent unable to find entry "10001:10001" in passwd database`                                           | Docker is too old. Docker Desktop 27.4 with Compose 2.31 fails while it copies the secret files into the containers.                                                                   | Update to Docker Engine 28 or newer and Compose 2.32 or newer (Docker Desktop: Check for updates). Check with `sh deploy/check-docker.sh`.                                                                                                                        |
| `RUSTFS_ACCESS_KEY_FILE points to an unreadable file` (or any `*_FILE` variable, from any service)       | The containers were started by hand (Docker Desktop button, `docker start`). Compose copies the secret files into a container only in `docker compose up`.                             | Run `make up`. It recreates the containers and copies the files.                                                                                                                                                                                                  |
| Gotenberg exits with `[FATAL] starting api: waiting for modules readiness: ... waiting for Chromium ...` | Chromium took longer to start than Gotenberg waits. About 30 s after boot: an old compose file. About 120 s: a slow host.                                                              | Update the repo and run `make up`. On a slow host raise the `GOTENBERG_*` start timeouts in `deploy/compose/.env` and run `docker compose -f deploy/compose/compose.yaml up -d gotenberg`. The steps are in [deploy.md](deploy.md#gotenberg-or-pdf-reports-fail). |
| `port is already allocated` or `address already in use` on 80 or 443                                     | Another stack or web server uses the port.                                                                                                                                             | Find it with `ss -ltnp \| grep -E ':(80\|443) '`. Stop the other compose stack (`make down`, `stack:down`, `loadtest/run.sh down`).                                                                                                                               |
| Browser warns about the certificate                                                                      | Expected. Caddy signs `localhost` with its own local CA.                                                                                                                               | Accept the warning once per browser.                                                                                                                                                                                                                              |
| Page looks stale, or Next.js shows a build error that a restart does not fix                             | Stale build cache.                                                                                                                                                                     | `rm -rf web/.next`, then restart.                                                                                                                                                                                                                                 |
| `api` keeps restarting, log says `SESSION_SECRET`                                                        | The secret is empty or shorter than 32 bytes.                                                                                                                                          | Set it in `deploy/compose/.env` ([setup step 6](#first-time-setup)) and run `make up`.                                                                                                                                                                            |
| `environment variable "X" required by secret "..." is not set`                                           | Your `deploy/compose/.env` is older than `.env.example` and lacks a line that compose turns into a secret file (`SMTP_PASSWORD`, `GOOGLE_CLIENT_SECRET` and so on).                    | Add the line from `.env.example`. An empty value is fine for the optional ones.                                                                                                                                                                                   |
| `api`, `worker` or `migrate` log `pg_hba.conf rejects connection ... no encryption`                      | `DATABASE_URL` and `MIGRATE_DATABASE_URL` in your `.env` still end with `?sslmode=disable`. Compose turns on TLS (`PGSSLMODE=verify-full`) and the database refuses plain connections. | Remove `?sslmode=disable` from both, then `make up`.                                                                                                                                                                                                              |
| You changed a secret in `.env`, but the container still uses the old one                                 | Compose does not notice a secret file's new content.                                                                                                                                   | `docker compose -f deploy/compose/compose.yaml up -d --force-recreate <service>`. (`deploy/backup/deploy.sh` does this by itself through a hash label.)                                                                                                           |
| `keys`, `s3-init` or `migrate` show `Exited (0)`                                                         | Expected: they are one-shot jobs. `keys` makes the internal passwords, `s3-init` makes the bucket and its users.                                                                       | Nothing. If `s3-init` exits with 1, read `docker compose -f deploy/compose/compose.yaml logs s3-init`.                                                                                                                                                            |
| Where is the OTP e-mail?                                                                                 | In Mailpit (profile `dev`, set by `COMPOSE_PROFILES=dev` in `.env`).                                                                                                                   | Use the command in [Local admin account](#local-admin-account) step 2. In way C and D1 it is also at <http://localhost:8025>.                                                                                                                                     |
| `no space left on device` while building                                                                 | Docker images and build cache fill the disk.                                                                                                                                           | `docker system df`, then `docker builder prune` and `docker image prune`. Do not prune volumes unless you want an empty database.                                                                                                                                 |
| `db` keeps restarting after a pull                                                                       | The volume holds PostgreSQL 16 data; the image is 19.                                                                                                                                  | [Reset the database](#reset-the-database).                                                                                                                                                                                                                        |

## Reference: what each way starts

```mermaid
flowchart LR
    subgraph A["A. Full stack: https://localhost"]
        a1["caddy :80 :443"] --> a2["web :3000"]
        a1 --> a3["api :4000"]
        a4["worker"]
        a5["migrate (one-off)"]
        a6["db · valkey · rustfs · gotenberg · mailpit"]
    end
    subgraph B["B. Web only: http://localhost:3000"]
        b1["next dev :3000<br/>MSW answers the api"]
    end
    subgraph C["C. Backend on the host"]
        c1["Docker: caddy :80 :443 · web<br/>db :5432 · valkey :6379 · rustfs :9000<br/>gotenberg :3000 · mailpit :1025 :8025"]
        c2["Host: api :4000 · worker :4001"]
        c1 --- c2
    end
    subgraph D["D. Tests"]
        d1["D1: full stack as A<br/>project cre-e2e, mailpit 127.0.0.1:8025"]
        d2["D2: next dev :3100<br/>no Docker"]
    end
    subgraph E["E. Load test"]
        e1["as A without web and mailpit<br/>2 api replicas, k6 on the host network"]
    end
```
