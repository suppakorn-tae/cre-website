# Architecture: how the system works

A developer's tour of Construction Risk Expert (CRE): what runs where, how a request travels, how a score is made and stored, and where each piece of code lives.
This page explains. The specs decide: when they disagree with this page, the specs win ([specs index](specs/README.md)).

## Start here

| I want to                                       | Go to                                                             |
| ----------------------------------------------- | ----------------------------------------------------------------- |
| See every container and network                 | [The system at a glance](#the-system-at-a-glance)                 |
| Follow a click from the browser to the database | [A request, end to end](#a-request-end-to-end)                    |
| Understand log in, sign-up and Google sign-in   | [Sign-in](#sign-in)                                               |
| Know when a score is calculated                 | [From answers to stored results](#from-answers-to-stored-results) |
| Understand PDF reports and exports              | [Background jobs](#background-jobs)                               |
| Read the tables and how they relate             | [Data model](#data-model)                                         |
| Find where code goes                            | [Code layout](#code-layout)                                       |
| Add a feature                                   | [guides/add-a-feature.md](guides/add-a-feature.md)                |
| Call the API from a client                      | [guides/api.md](guides/api.md)                                    |
| Look up a term                                  | [glossary.md](glossary.md)                                        |

Four ideas explain most of the design:

- **One public door.** Only Caddy listens on the internet (ports 80 and 443). Everything else sits on an internal network.
- **Contract first.** The OpenAPI file is the single source of the API shape. Go and TypeScript code are generated from it.
- **Score once, read many.** The api scores a version when the user submits it and stores the numbers. Reading never recalculates.
- **Slow work is a job.** PDF reports and research exports run in the worker, off the request path.

## The system at a glance

Everything runs in Docker Compose ([`compose.yaml`](../deploy/compose/compose.yaml)). Production adds [`compose.prod.yaml`](../deploy/compose/compose.prod.yaml); the optional backup is [`compose.backup.yaml`](../deploy/compose/compose.backup.yaml).

```mermaid
flowchart LR
    user([Browser])
    google([Google sign-in])
    smtp([SMTP service])
    offsite([Off-site S3 bucket])

    subgraph public["public-net"]
        caddy["caddy<br/>:80 and :443"]
    end

    subgraph private["private-net (internal: no route to the internet)"]
        web["web<br/>Next.js :3000"]
        api["api<br/>Go + chi :4000"]
        worker["worker<br/>Go + asynq"]
        db[("db<br/>PostgreSQL 19")]
        valkey[("valkey<br/>sessions, queue, cache")]
        rustfs[("rustfs<br/>S3 files")]
        gotenberg["gotenberg<br/>HTML to PDF"]
        mailpit["mailpit<br/>dev profile only"]
        backup["backup<br/>backup profile only"]
        keys[["keys<br/>one-off"]]
        migrate[["migrate<br/>one-off"]]
        s3init[["s3-init<br/>one-off"]]
    end

    user --> caddy
    caddy -- "pages" --> web
    caddy -- "/api/v*" --> api
    web -- "server-side fetch" --> api
    api --> db
    api --> valkey
    api --> rustfs
    api -- "dev e-mail" --> mailpit
    worker --> db
    worker --> valkey
    worker --> rustfs
    worker --> gotenberg
    migrate -- "schema, seed, app role" --> db
    s3init -- "bucket and users" --> rustfs
    db <-- "WAL archive" --> backup
    api -. "egress-net" .-> google
    api -. "egress-net" .-> smtp
    backup -. "egress-net" .-> offsite
```

| Service     | What it is                                                                                                       | Networks                    |
| ----------- | ---------------------------------------------------------------------------------------------------------------- | --------------------------- |
| `caddy`     | Reverse proxy. Terminates TLS, sets the security headers, routes `/api/v*` to the api and the rest to web        | `public-net`, `private-net` |
| `web`       | Next.js app (pages, server components). Serves TLS to Caddy                                                      | `private-net`               |
| `api`       | Go HTTP api: chi router, handlers, services, the risk engine. Reaches Google and the SMTP service                | `private-net`, `egress-net` |
| `worker`    | Go job runner: PDF reports, research exports and housekeeping. Serves `/healthz` and `/metrics` on loopback only | `private-net`               |
| `db`        | PostgreSQL 19. The system of record                                                                              | `private-net`               |
| `valkey`    | Valkey 8 with ACL users, TLS only. Sessions, rate limits, one-time codes, job queue, cache                       | `private-net`               |
| `rustfs`    | S3-compatible file store. Holds `reports/` and `exports/`                                                        | `private-net`               |
| `gotenberg` | Renders HTML to PDF with Chromium                                                                                | `private-net`               |
| `migrate`   | One-off. Runs migrations, loads the indicator catalogue, sets the password of the app database role              | `private-net`               |
| `keys`      | One-off, no network. Makes the internal CA and the internal passwords in the `keys` volume                       | none                        |
| `s3-init`   | One-off. Makes the bucket and the app users in rustfs                                                            | `private-net`               |
| `mailpit`   | Catches e-mail so you can read one-time codes. Only with `COMPOSE_PROFILES=dev`                                  | `private-net`               |
| `backup`    | pgBackRest and the report mirror. Only with `BACKUP_ENABLED=true`                                                | `private-net`, `egress-net` |

### Stack

| Part    | Technology                                                                  |
| ------- | --------------------------------------------------------------------------- |
| Backend | Go, chi, oapi-codegen, pgx and sqlc, asynq                                  |
| Web     | Next.js, TypeScript, Tailwind CSS, Radix UI, next-intl, TanStack Query, MSW |
| Data    | PostgreSQL 19, Valkey, RustFS (S3)                                          |
| Other   | Gotenberg (PDF), Caddy (proxy and TLS)                                      |

Exact versions live in `backend/go.mod`, `.nvmrc` and `package.json`. The stack is fixed: do not pick alternatives.

### Networks

- `public-net` holds Caddy and nothing else.
- `private-net` is `internal: true`: containers on it cannot reach the internet. Every hop on it is TLS, checked against an internal CA that the `keys` service makes.
- `egress-net` is the only way out. Only the api (Google, SMTP) and `backup` (the off-site bucket) join it.
- Caddy has a fixed address on `private-net` (default `172.30.0.2`), so the api can trust it and nothing else to tell it the client address.
- Secrets are files in `/run/secrets`, never environment variables. See [deploy-reference.md](runbooks/deploy-reference.md#where-secrets-live).

Start order: `keys` first. The data services (`db`, `valkey`, `rustfs`, `gotenberg`) and `web` wait for it. `migrate` waits for a healthy `db`, and `s3-init` for `rustfs`. The api and worker wait for `migrate` and `s3-init` to finish and for their data services to be healthy. Caddy waits for `web` and `api`.

## A request, end to end

The browser talks to one origin. Caddy sends `/api/v*` to the api and everything else to web. Web renders pages and, for server components, calls the api itself over the private network with the user's cookies.

```mermaid
sequenceDiagram
    autonumber
    actor B as Browser
    participant C as Caddy
    participant W as web
    participant A as api
    participant V as Valkey
    participant P as PostgreSQL

    B->>C: GET /projects
    C->>W: page request
    W->>A: GET /api/v1/projects (session cookie forwarded)
    A->>V: session and account record
    A->>P: query (own projects only)
    A-->>W: JSON
    W-->>B: HTML

    B->>C: POST /api/v1/projects (cookie + X-CSRF-Token)
    C->>A: proxied, X-Forwarded-For set by Caddy
    Note over A: RequestID, RealIP, metrics, log, recover, timeout, CSRF
    A->>V: check the session
    A->>P: handler calls service, service calls sqlc queries
    A-->>B: JSON (errors use one envelope)
```

What each step relies on:

- **Session cookie.** `__Host-cre_session` is httpOnly, Secure and SameSite=Lax. It holds a signed token (HS256) that names the account and its session version. On every request the api loads the account record (Valkey cache, PostgreSQL on a miss) and refuses the token if the account is not active or the version changed. The role always comes from the record, never from the token. In local http development the cookie names drop the `__Host-` prefix.
- **Session registry.** Each session is also a key in Valkey with an idle timeout (30 minutes, or 7 days with "keep me logged in"). A session not used for that long ends by itself. The account page lists the sessions and can end them.
- **CSRF.** A double-submit token. `GET /auth/csrf` sets the `__Host-cre_csrf` cookie; the client echoes it in the `X-CSRF-Token` header on every POST, PUT, PATCH and DELETE. When an `Origin` header is present it must be an allowed origin. A mismatch gives 403 `csrf_invalid`.
- **Client address.** Caddy sets `X-Forwarded-For` to the TCP peer and drops one the client sent (behind the Cloudflare proxy, `EDGE_PROXY=cloudflare`, Caddy takes it from `CF-Connecting-IP`, believed only from Cloudflare's published ranges, and still writes the one entry; [details](runbooks/deploy-reference.md#client-address-and-private-net)). The api's `RealIP` middleware believes that header only from `TRUSTED_PROXIES` (Caddy's address). Sessions, the audit log, rate limits and logs all use this address.
- **Headers.** Caddy adds the security headers and a deny-all policy on `/api/v*`. Pages get a nonce-based policy from [`proxy.ts`](../web/src/proxy.ts).
- **Errors.** Every error is `{"error": {"code", "message", "request_id"}}`. The web app maps `code` to Thai text; `message` is for developers. See [guides/api.md](guides/api.md#errors).
- **Ownership.** A query for a project, version or job includes the owner. Another user's data (an admin's too) looks absent, so the api answers 404. Admin routes read users, advice and thresholds, never other users' projects.

Router: [`router.go`](../backend/internal/http/router.go). Middleware: [`middleware/`](../backend/internal/http/middleware).

## Sign-in

Three ways in: e-mail with a one-time code at sign-up, e-mail and password afterwards, and Google. All of them end the same way: a session cookie.

### E-mail sign-up and log in

```mermaid
sequenceDiagram
    autonumber
    actor U as User
    participant A as api
    participant V as Valkey
    participant M as Mail
    participant P as PostgreSQL

    U->>A: POST /auth/register/start (e-mail, password, consent)
    A->>V: store the pending sign-up
    A->>M: send a 6-digit code
    A-->>U: 200
    U->>A: POST /auth/register/verify (e-mail, code)
    A->>V: check the code
    A->>P: create the account (password hashed with Argon2id)
    A-->>U: 201 and the session cookie
    Note over U,A: Later: POST /auth/login sets the cookie. Forgot password sends a new code.
```

- Nothing reaches PostgreSQL until the code is verified.
- A code is valid for 10 minutes. More than 5 wrong tries lock it. A new code can be asked for once per 60 seconds.
- Without "keep me logged in" the cookie is a session cookie (`SESSION_TTL`). With it, it lasts `REMEMBER_TTL`.
- Log in answers `invalid_credentials` for a wrong e-mail or password without saying which. Forgot password answers the same way whether or not the e-mail is registered.
- The sign-up, log in and password-reset routes have a per-IP and a per-e-mail rate limit, counted in Valkey.
- Code: [`handler/auth`](../backend/internal/http/handler/auth), [`service/auth`](../backend/internal/service/auth), [`service/session`](../backend/internal/service/session). Mail templates: [`templates/mail`](../backend/templates/mail).

### Google sign-in

The api is the OpenID Connect client. Google needs `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` and a redirect URL; without them the Google routes answer 503.

```mermaid
sequenceDiagram
    autonumber
    actor U as User
    participant A as api
    participant V as Valkey
    participant G as Google

    U->>A: POST /auth/google/start (intent)
    A->>V: store state, nonce, PKCE verifier, intent (10 minutes)
    A-->>U: authorization URL
    U->>G: sign in at Google
    G-->>U: redirect to /auth/google/callback
    U->>A: GET /auth/google/callback?code&state
    A->>G: exchange the code, check the ID token
    A-->>U: 302 to the web app with ?result=...
    Note over A,U: Known account: session cookie. New identity: parked in Valkey, then POST /auth/google/complete creates the account.
```

The `intent` is `login`, `signup`, `link` (add Google to the signed-in account) or `reauth` (prove who you are again for 5 minutes before a sensitive change). Guide for the Google Cloud side: [Google sign-in](runbooks/deploy-reference.md#google-sign-in).

## From answers to stored results

A user fills in answers for 55 indicators; the api scores them once, on submit, and stores every number. Reading a result reads rows. It never calls the engine.

```mermaid
flowchart LR
    new["New version<br/>freeze value, dates,<br/>thresholds, rounding"] --> ans["Answers<br/>X, y1, y2, y3<br/>autosaved"]
    ans --> sub{"Submit"}
    sub --> conv["Convert units<br/>baht and days to %"]
    conv --> eng["Engine<br/>RL, RI_C, RI_T, RI_E,<br/>RI_max, RM, level, advice lists"]
    eng --> store[("risk_result<br/>result_advice_list")]
    store --> read["Results, plan, PDF,<br/>compare, dashboard<br/>read the stored rows"]
```

1. **New version.** Creating a version copies the project's value, start and end dates, the rounding settings and every threshold into the version. Later edits to the project or to admin thresholds never change an old version.
2. **Answers.** Each indicator takes `X` (a number in its own unit), `y1` (cost impact, baht or %), `y2` (time impact, days or %) and `y3` (ticked environmental options A to I). Answers are saved as you type. An indicator is complete when all four are given.
3. **Submit.** In one transaction the api locks the version, converts `y1` and `y2` to percentages with the frozen project value and dates, calls the pure [engine](../backend/internal/engine) for each complete indicator, and stores the rows. Any failure rolls the whole submit back. Only the latest version can be submitted.
4. **Stored result.** One row per indicator holds the inputs as scored, `RL`, `RI_C`, `RI_T`, `RI_E`, `RI_max`, `RM` and the level. The database re-checks the level against `RM`. Which advice lists apply is stored; the advice text is not, so an admin edit shows on the next read.
5. **Strategy.** For each H or VH indicator the user picks one of reduce, transfer, avoid or accept. It is kept per version and survives a resubmit while the indicator stays H or VH.
6. **Read.** Results, plan, PDF report, dashboard and compare all read these rows.

What the engine does for one indicator:

```mermaid
flowchart LR
    in["Answers as entered<br/>X, y1, y2, y3"] --> conv["Unit conversion<br/>baht to %, days to %"]
    conv --> rl["RL<br/>likelihood"]
    conv --> ric["RI_C<br/>cost"]
    conv --> rit["RI_T<br/>time"]
    conv --> rie["RI_E<br/>environment"]
    ric --> rimax["RI_max"]
    rit --> rimax
    rie --> rimax
    rl --> rm["RM = √(RL × RI_max)"]
    rimax --> rm
    rm --> lvl["Level<br/>VL, L, M, H, VH"]
    lvl --> adv["Advice lists<br/>H and VH only"]
```

The engine has no I/O: it takes one indicator's inputs and a snapshot and returns the scores. The formulas are in the [risk engine spec](specs/risk-engine/cre-risk-engine-and-indicators-v1.1.pdf); the terms are in the [glossary](glossary.md#scores-and-levels).

## Background jobs

Slow work does not run in a request. The api creates a `job` row, puts a task on a queue (asynq on Valkey) and answers `202` with the job id. The worker does the work. The browser polls `GET /jobs/{id}`.

```mermaid
sequenceDiagram
    autonumber
    actor U as User
    participant A as api
    participant P as PostgreSQL
    participant Q as Valkey queue
    participant W as worker
    participant G as Gotenberg
    participant S as RustFS

    U->>A: POST .../reports
    A->>P: insert job (queued)
    A->>Q: enqueue on "reports"
    A-->>U: 202 and job_id
    W->>Q: take the task
    W->>P: job running, read the stored results
    W->>G: HTML to PDF
    W->>S: upload reports/job_id.pdf
    W->>P: job done
    loop until done, failed or expired
        U->>A: GET /jobs/{id}
    end
    U->>A: GET /reports/{job_id}/download
    A->>S: stream the file
    A-->>U: PDF
```

- **Queues.** `reports`, `exports` and `maintenance`, each with its own concurrency. The worker re-queues jobs left queued or running when it starts, and on shutdown it lets running jobs finish.
- **Job status.** `queued`, `running`, `done`, `failed`, `expired`. Only the requester can read a job.
- **Reports.** The worker reads stored results and never calls the engine. A version keeps one current PDF: a newer report replaces the older file and marks the older job `expired`. Asking again for an unchanged submission returns the existing job.
- **Exports.** An admin asks for a research export. It is a pseudonymised ZIP with no e-mails, in `exports/`, valid for 7 days.
- **Sweeps.** A daily task at 03:00 Asia/Bangkok deletes expired export files. A task every 10 minutes fails jobs stuck past their time limit.
- **Timeouts.** Reports 5 minutes, exports 25 minutes, the PDF call 120 seconds, by default. See [PDF timeout settings](runbooks/deploy-reference.md#pdf-timeout-settings).

Code: [`worker/`](../backend/internal/worker), [`service/jobs`](../backend/internal/service/jobs), [`adapter/queue`](../backend/internal/adapter/queue).

## Data model

PostgreSQL holds 29 tables, made by the timestamped files in [`backend/migrations/`](../backend/migrations). This is the shape; the full design with every column and check is in the [database design](specs/database/cre-database-design-v1.pdf).

```mermaid
erDiagram
    account ||--o{ project : owns
    island ||--o{ project : "located on"
    project_type ||--o{ project : "typed as"
    project ||--o{ assessment_version : "has versions"
    assessment_version ||--o{ version_rl_threshold : "frozen RL thresholds"
    assessment_version ||--o{ version_impact_threshold : "frozen RI_C and RI_T"
    assessment_version ||--o{ answer : "has answers"
    answer ||--o{ answer_y3 : "ticked options"
    answer ||--o| risk_result : "scored on submit"
    risk_result ||--o{ result_advice_list : "advice lists"
    risk_result ||--o| strategy_choice : "chosen strategy"

    dimension ||--o{ factor : groups
    factor ||--o{ indicator : groups
    indicator ||--o{ answer : "answered by"
    indicator ||--o{ advice_item : "advice"
    indicator ||--o{ version_rl_threshold : "copied into"
    ri_e_option ||--o{ answer_y3 : "chosen as"

    account ||--o{ job : requests
    job ||--o| report_job : "kind report"
    job ||--o| export_job : "kind export"
    report_job }o--|| assessment_version : "for"
    export_job ||--o{ export_job_account : "selected accounts"
    account ||--o{ export_job_account : "included in"
    account ||--o{ audit_log : "admin actions"

    account {
        uuid id PK
        citext email
        enum role "user or admin"
        enum status "active, deactivated, deleted"
        int session_version
    }
    project {
        uuid id PK
        uuid owner_id FK
        varchar nickname
        numeric value_baht
        date start_date
        date end_date
        timestamptz deleted_at
    }
    assessment_version {
        uuid id PK
        uuid project_id FK
        int version_no
        enum status "draft or submitted"
        numeric snap_value_baht
    }
    answer {
        uuid version_id PK
        text indicator_code PK
        numeric x
        numeric y1_value
        numeric y2_value
    }
    risk_result {
        uuid version_id PK
        text indicator_code PK
        numeric rl
        numeric ri_max
        numeric rm
        enum level "VL, L, M, H, VH"
    }
    job {
        uuid id PK
        enum kind "report or export"
        enum status "queued to expired"
        text object_key
    }
```

Not drawn, to keep the picture readable:

- **Catalogue text.** `dimension_text`, `factor_text`, `indicator_text`, `ri_e_option_text` and `advice_item_text` hold the words per `locale`. Only Thai is served today. Adding a language means adding rows, not columns.
- **Shared impact table.** `impact_table` holds the RI_C and RI_T thresholds that every indicator uses. A version copies them into `version_impact_threshold`.
- **Keys.** Indicator codes such as `EC-MG-1` are the keys of the catalogue. Ids of accounts, projects, versions and jobs are UUIDs made by the app.
- **Soft delete.** Projects and versions have `deleted_at`. A deleted account is anonymised in place (no e-mail, password or Google id), and its rows stay.
- **Append-only audit.** The app database role can insert and read `audit_log`, never update or delete it.
- **Roles.** `migrate` runs as the schema owner (`cre_owner`). The api and worker run as `cre_app`, which has only the grants the app needs.

## Code layout

The folder-by-folder map is in [repo-structure.md](repo-structure.md). This is how the pieces connect.

```mermaid
flowchart TD
    contract["contracts/openapi<br/>paths and schemas"] -- "make gen" --> bundle["dist/openapi.yaml<br/>(not committed)"]
    bundle --> gogen["backend/internal/http/api<br/>oapi-codegen: types, responses"]
    bundle --> tsgen["web/src/lib/api/generated<br/>openapi-typescript: types"]
    mig["backend/migrations"] --> sqlc
    sql["backend/internal/dal/queries/*.sql"] --> sqlc["backend/internal/dal/sqlc<br/>generated Go"]
    tsgen --> client["web/src/lib/api<br/>openapi-fetch client"]
    client --> feat["web/src/features/*<br/>TanStack Query hooks"]
    msw["web/src/mocks<br/>MSW handlers"] -. "mock mode" .-> feat
    cat["web/messages/th/*.json"] --> feat
```

### Backend

A request flows **handler, service, repository (sqlc), PostgreSQL**. Each layer only calls the one below it.

| Layer      | Folder                                 | Does                                                                             |
| ---------- | -------------------------------------- | -------------------------------------------------------------------------------- |
| Handler    | `internal/http/handler/<domain>`       | Decode the request, call a service, encode the response with the generated types |
| Service    | `internal/service/<domain>`            | Business rules and transactions. Decides who may see what                        |
| Repository | `internal/dal/queries/<domain>.sql`    | Hand-written SQL. `sqlc` turns it into typed Go in `internal/dal/sqlc`           |
| Engine     | `internal/engine`                      | Pure scoring. No database, no clock                                              |
| Adapters   | `internal/adapter/<name>`              | One client per outside system: mailer, oidc, pdf, queue, s3, valkey              |
| Worker     | `internal/worker/<job>`                | Job handlers for reports, exports and sweeps                                     |
| Platform   | `internal/platform`, `internal/config` | Shared plumbing: dependencies, health, logging, metrics, typed configuration     |

Three programs share the module: `cmd/api`, `cmd/worker` and `cmd/migrate`. Each domain gives the router a `Routes(r, deps)` function, so a feature adds its routes without editing the shared router.

### Web

- `src/app/` holds routes only. A page renders a feature.
- `src/features/<feature>/` holds everything for one screen area: components, `api.ts` (queries and mutations), rules, `mocks.ts` and tests.
- `src/components/ui/` is the shared kit. Colours, spacing and type come from tokens in `src/styles/tokens.css`.
- Text comes from `messages/th/<feature>.json` through next-intl. A lint step fails on hard-coded text.
- `src/lib/api/` is the typed client. The browser client calls `/api/v1` and adds the CSRF header; the server client calls the api container and forwards the cookies.
- In mock mode (`NEXT_PUBLIC_API_MOCKS=1`) MSW answers the calls, so the UI runs without a backend. See [dev.md](runbooks/dev.md#b-web-only-with-mocks).

## The design diagram

The architecture spec (v2.3) has one picture of the whole system. This page is the developer's reading of it.

[![CRE architecture v2.3](specs/architecture/cre-architecture-v2.3.png)](specs/architecture/cre-architecture-v2.3.png)

Source: [`cre-architecture-v2.3.drawio`](specs/architecture/cre-architecture-v2.3.drawio). Decisions: [`cre-architecture-decisions.md`](specs/architecture/cre-architecture-decisions.md).

## Where to read more

| Topic                             | Where                                                                                                                                  |
| --------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| Requirements and use cases        | [specs/requirements](specs/requirements/cre-requirements-usecase.pdf)                                                                  |
| Scoring, thresholds, advice       | [specs/risk-engine](specs/risk-engine/cre-risk-engine-and-indicators-v1.1.pdf)                                                         |
| Architecture and its decisions    | [specs/architecture](specs/architecture/cre-architecture-decisions.md) and the [diagram](specs/architecture/cre-architecture-v2.3.png) |
| Tables, keys, checks, write paths | [specs/database](specs/database/cre-database-design-v1.pdf)                                                                            |
| Screens                           | [specs/ux-ui](specs/ux-ui/CRE-hifi-ui.drawio) and the [user flow](specs/user-flow/cre-userflow.drawio)                                 |
| Security mappings                 | [security/](security/policies.md)                                                                                                      |
| Run it, deploy it, restore it     | [runbooks](runbooks/dev.md)                                                                                                            |
