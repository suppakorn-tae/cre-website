# Guide: the API for clients

How to call the CRE HTTP API: where it lives, how to sign in, how writes are protected, what errors look like and how to read the contract.
The contract itself is [`contracts/openapi/`](../../contracts/openapi/openapi.yaml). When this page and the contract disagree, the contract wins. How a request travels through the system is in [architecture.md](../architecture.md#a-request-end-to-end).

## Start here

| I want to                             | Go to                                               |
| ------------------------------------- | --------------------------------------------------- |
| Make my first call                    | [Quick tour](#quick-tour)                           |
| Know which URL to call                | [Base path](#base-path)                             |
| Sign in and keep the session          | [Authentication](#authentication)                   |
| Send a POST, PUT, PATCH or DELETE     | [CSRF](#csrf)                                       |
| Handle a failed call                  | [Errors](#errors)                                   |
| Know why I got 429                    | [Rate limits](#rate-limits)                         |
| Page through a list                   | [Lists and pages](#lists-and-pages)                 |
| Start a PDF or export and wait for it | [Long-running work](#long-running-work)             |
| Retry safely                          | [Retries and idempotency](#retries-and-idempotency) |
| Read the OpenAPI file                 | [Read the contract](#read-the-contract)             |
| Use the generated TypeScript client   | [The web client](#the-web-client)                   |
| Look up codes, limits and headers     | [Reference](#reference)                             |

## Quick tour

The api has one origin with the web app. These calls use the local stack from [dev.md](../runbooks/dev.md#a-full-stack) (`https://localhost`, a self-signed certificate, hence `-k`). In local development the cookie names have no `__Host-` prefix; the jar below works either way.

```sh
BASE=https://localhost/api/v1
JAR=$(mktemp)

# 1. Get a CSRF token. It sets the cookie and returns the same value.
CSRF=$(curl -sk -c "$JAR" -b "$JAR" "$BASE/auth/csrf" | jq -r .csrf_token)

# 2. Log in. This sets the session cookie.
curl -sk -c "$JAR" -b "$JAR" -X POST "$BASE/auth/login" \
  -H "X-CSRF-Token: $CSRF" -H 'Content-Type: application/json' \
  -d '{"email":"you@example.com","password":"your-password","keep_logged_in":false}'

# 3. Read your own projects.
curl -sk -b "$JAR" "$BASE/projects"
```

Check: step 3 answers `200` with `items`, `page`, `page_size` and `total`. Without the cookie it answers `401` with code `unauthenticated`.

Call `GET /auth/csrf` again after you log in or out.

## Base path

- Every endpoint is under `/api/v1`, on the same origin as the web app (production: `https://conriskexpert.com/api/v1`). The version is in the path.
- Caddy routes `/api/v*` to the api and everything else to the web app.
- `GET /api/v1/healthz` answers the liveness probe through Caddy. `/readyz` and `/metrics` are not routed from outside.
- JSON everywhere except file downloads. Field names are `snake_case`. Ids are UUIDs. Times are UTC, RFC 3339 (`2026-11-30T09:15:00Z`).
- A request that takes longer than the server's timeout (30 seconds by default) is cut with `504` and code `timeout`.

## Authentication

A signed-in user holds a session cookie.

- Name: `__Host-cre_session`. It is httpOnly, Secure and SameSite=Lax. You cannot read it from script, and a browser sends it by itself.
- Local development over plain http uses `cre_session` instead, because browsers refuse a `__Host-` cookie that is not Secure.
- Get one with `POST /auth/login`, `POST /auth/register/verify` (sign-up) or a Google sign-in. `POST /auth/logout` clears it.
- Without "keep me logged in" (`keep_logged_in: false`) it is a session cookie that lasts `SESSION_TTL` (12 hours in the example env). With it, it lasts `REMEMBER_TTL` (30 days).
- A session also ends after a time without use: 30 minutes, or 7 days with "keep me logged in".
- A missing, expired or ended session answers `401` with code `unauthenticated`. Sign in again.
- `GET /auth/me` returns the signed-in account.
- A user can read only their own data. Another user's project, version or job answers `404`, not `403`, and admins get the same answer. Admin endpoints are under `/admin` and need the `admin` role (`403` otherwise).

Server-side callers (the Next.js server) forward the same two cookies and call the api container directly.

## CSRF

State-changing requests (`POST`, `PUT`, `PATCH`, `DELETE`) need a double-submit token.

1. `GET /auth/csrf` sets the cookie `__Host-cre_csrf` and returns `{"csrf_token": "..."}`. The cookie is readable by script on purpose.
2. Send the value in the header `X-CSRF-Token`.
3. The header must equal the cookie. If an `Origin` header is present, it must be this site's origin (or an allowed one). A request with no `Origin` (a server-side call) is accepted when the token matches.

A missing or wrong token, or a foreign origin, answers `403` with code `csrf_invalid`. `GET`, `HEAD` and `OPTIONS` need no token.

## Errors

Every error uses one envelope:

```json
{
  "error": {
    "code": "not_found",
    "message": "job not found",
    "request_id": "9f2c1d7a4be84c6f"
  }
}
```

- `code` is a stable machine code. Branch on it, not on the status alone.
- `message` is for developers. Never show it to a user: the web app maps `code` to Thai text.
- `request_id` is the same id as the `X-Request-Id` response header and the server log lines. Quote it in a bug report.

### Validation errors

A body or parameter that fails validation answers `422` with code `validation_failed` and a `fields` list. Each entry has a JSON pointer and a machine code for that field.

```json
{
  "error": {
    "code": "validation_failed",
    "message": "the request failed validation",
    "request_id": "9f2c1d7a4be84c6f",
    "fields": [
      { "field": "/password", "code": "password_too_short" },
      { "field": "/password_confirmation", "code": "password_mismatch" }
    ]
  }
}
```

Show each field's message next to that field. Which codes an operation can return is in its description in `contracts/openapi/paths/`.

### Statuses

| Status | Meaning                                              | Typical `code`                                                                     |
| ------ | ---------------------------------------------------- | ---------------------------------------------------------------------------------- |
| 400    | Malformed request: not JSON, or a bad `page`         | `bad_request`                                                                      |
| 401    | No valid session, or wrong credentials               | `unauthenticated`, `invalid_credentials`                                           |
| 403    | Not allowed: wrong role, CSRF, or a disabled account | `forbidden`, `csrf_invalid`, `account_unavailable`, `reauth_required`              |
| 404    | Not found, or not yours                              | `not_found`                                                                        |
| 405    | Method not allowed on this path                      | `method_not_allowed`                                                               |
| 409    | The request conflicts with the current state         | `version_not_editable`, `project_limit_reached`, `email_taken`, `report_not_ready` |
| 410    | Gone: an export file has expired                     | `export_expired`                                                                   |
| 422    | Validation failed (see above)                        | `validation_failed`, `otp_invalid`, `otp_expired`                                  |
| 429    | Rate limit or cool-down                              | `rate_limited`, `otp_resend_cooldown`                                              |
| 500    | Server error                                         | `internal`                                                                         |
| 503    | A dependency is unavailable                          | `mail_unavailable`, `google_unavailable`                                           |
| 504    | The request timed out                                | `timeout`                                                                          |

## Rate limits

Routes that cost something or can be guessed at (sign-up, log in, one-time codes, password change, report requests) are limited with a fixed window kept in Valkey, so every api replica shares the count.

- Over the limit: `429` with code `rate_limited` and a `Retry-After` header in seconds. Wait that long.
- The one-time-code routes also have a 60-second cool-down: `429` with code `otp_resend_cooldown`.
- Limits count per client IP, per e-mail in the body, or per signed-in account, depending on the route.
- If Valkey is down the limiter lets the request through and logs the error. A Valkey outage does not lock users out.
- Every limit can be changed with the environment variables `<NAME>_LIMIT` and `<NAME>_WINDOW` (for example `RL_LOGIN_IP_LIMIT=40`). Names and defaults are in the [reference](#reference).

## Lists and pages

List endpoints (for example `GET /projects`) take two query parameters and answer with the page and its totals.

| Parameter   | Default | Range    |
| ----------- | ------- | -------- |
| `page`      | 1       | 1 and up |
| `page_size` | 20      | 1 to 100 |

```json
{ "page": 1, "page_size": 20, "total": 3, "items": [] }
```

A value out of range answers `400` with code `bad_request`. Lists that are not paged (the catalogue, islands, project types, versions of one project) return everything.

## Long-running work

A PDF report or a research export is built in the background. The api answers `202` with `{"job_id": "..."}` and you poll.

1. `POST /projects/{project_id}/versions/{version_id}/reports` returns `202` and a `job_id`.
2. `GET /jobs/{id}` until `status` is `done`, `failed` or `expired`. Back off between polls. Only the requester can read a job.
3. `GET /reports/{job_id}/download` streams the PDF. `?disposition=inline` lets a browser show it in a frame; the default is `attachment`.

A `409` with code `report_not_ready` means you asked to download before the job was `done`. Exports work the same way under `/admin/exports`, and an export file expires after 7 days (`410`, `export_expired`).

## Retries and idempotency

There is no `Idempotency-Key` header. Safety comes from how each call is built:

- `GET`, and `PUT` of one indicator's answer (`putAnswer`), are safe to repeat: the same call leaves the same state.
- Asking again for a report of an unchanged submission returns the existing `job_id` instead of a second job.
- Creating things (`POST /projects`, a new version) is not idempotent. Do not blindly repeat it after a timeout: list first.
- The catalogue (`GET /catalogue`) sends a strong `ETag`. Send it back in `If-None-Match` and an unchanged answer is `304` with no body.
- After a `429`, wait for `Retry-After`. After a `5xx` or `504`, retry reads with a growing delay.

## Read the contract

The source is [`contracts/openapi/`](../../contracts/openapi):

| File                    | Holds                                                                                    |
| ----------------------- | ---------------------------------------------------------------------------------------- |
| `openapi.yaml`          | Title, server (`/api/v1`), the two security schemes, shared parameters and responses     |
| `paths/<domain>.yaml`   | The endpoints of one domain, with notes on who may call them and which codes they return |
| `schemas/<domain>.yaml` | The types of one domain                                                                  |
| `schemas/common.yaml`   | Error envelope, paging, enums such as `RiskLevel` and `JobStatus`                        |

`make gen` joins them into one file, `contracts/openapi/dist/openapi.yaml` (not committed). Open that file in any OpenAPI viewer. Domains: account, admin, assessments, auth, catalogue, compare, dashboard, jobs, projects, reports, results, versions.

Each operation has an `operationId` (for example `getJob`). Security: `sessionCookie` plus `csrfToken` by default; operations that are open to everyone say `security: []`. Handlers are tested against this file, so what it says is what the api does.

Changing the contract is its own `contract` issue and PR. See [add-a-feature.md](add-a-feature.md#1-contract).

## The web client

The web app does not hand-write calls. [`web/src/lib/api/`](../../web/src/lib/api) holds a typed client built on `openapi-fetch`, with types generated from the contract by `openapi-typescript` into `generated/schema.d.ts`.

```ts
import { browserApi } from "@/lib/api/client";

const { data } = await browserApi().GET("/jobs/{id}", {
  params: { path: { id: jobId } },
});
```

- Paths, parameters and responses are checked by TypeScript. A contract change that breaks a call fails `pnpm --dir web typecheck`.
- `browserApi()` calls `/api/v1` and adds `X-CSRF-Token` to writes, read from the CSRF cookie. `serverApi()` (server components) calls the api container and forwards the session and CSRF cookies.
- A non-2xx answer throws an `ApiError` with `status`, `code`, `requestId` and `fields`. Map `code` to a Thai catalogue key; never show `message`.
- In mock mode, MSW handlers in `web/src/mocks/` answer the same paths ([dev.md](../runbooks/dev.md#b-web-only-with-mocks)).

## Reference

### Headers and cookies

| Name                    | Direction | Meaning                                                                       |
| ----------------------- | --------- | ----------------------------------------------------------------------------- |
| `__Host-cre_session`    | cookie    | Session. httpOnly, Secure, SameSite=Lax. `cre_session` in local http          |
| `__Host-cre_csrf`       | cookie    | CSRF token, readable by script. `cre_csrf` in local http                      |
| `X-CSRF-Token`          | request   | Must equal the CSRF cookie on POST, PUT, PATCH and DELETE                     |
| `X-Request-Id`          | response  | Id of the request, also in error bodies and logs. A value you send is ignored |
| `Retry-After`           | response  | Seconds to wait after a `429`                                                 |
| `ETag`, `If-None-Match` | both      | Cache check for the catalogue                                                 |

### Rate limit defaults

Each limit has the form `<NAME>_LIMIT` requests per `<NAME>_WINDOW`.

| Name                       | Route                          | Counted per | Default        |
| -------------------------- | ------------------------------ | ----------- | -------------- |
| `RL_SIGNUP_IP`             | `POST /auth/register/start`    | IP          | 10 per hour    |
| `RL_SIGNUP_EMAIL`          | `POST /auth/register/start`    | e-mail      | 5 per hour     |
| `RL_OTP_IP`                | `POST /auth/register/verify`   | IP          | 30 per 15 min  |
| `RL_OTP_EMAIL`             | `POST /auth/register/verify`   | e-mail      | 20 per 15 min  |
| `RL_OTP_RESEND_IP`         | `POST /auth/register/resend`   | IP          | 10 per 15 min  |
| `RL_OTP_RESEND_MAIL`       | `POST /auth/register/resend`   | e-mail      | 5 per 15 min   |
| `RL_LOGIN_IP`              | `POST /auth/login`             | IP          | 20 per 15 min  |
| `RL_LOGIN_EMAIL`           | `POST /auth/login`             | e-mail      | 10 per 15 min  |
| `RL_RESET_REQ_IP`          | `POST /auth/password/forgot`   | IP          | 10 per hour    |
| `RL_RESET_REQ_EMAIL`       | `POST /auth/password/forgot`   | e-mail      | 5 per hour     |
| `RL_RESET_VERIFY_IP`       | `POST /auth/password/reset`    | IP          | 20 per 15 min  |
| `RL_RESET_VERIFY_EMAIL`    | `POST /auth/password/reset`    | e-mail      | 10 per 15 min  |
| `RL_GOOGLE_IP`             | `/auth/google/*`               | IP          | 30 per 15 min  |
| `RL_ACCOUNT_PASSWORD`      | change password, unlink Google | account     | 10 per 15 min  |
| `RL_ACCOUNT_DELETE`        | `DELETE /account`              | account     | 5 per 15 min   |
| `RL_ACCOUNT_SESSIONS`      | sign out a device or others    | account     | 30 per 15 min  |
| `RL_ACCOUNT_SESSIONS_LIST` | `GET /account/sessions`        | account     | 120 per 15 min |
| `RL_REPORT_REQUEST`        | `POST .../reports`             | account     | 10 per 10 min  |

### Where it is implemented

| Topic                       | Code                                                                                                                                         |
| --------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| Router and middleware order | [`router.go`](../../backend/internal/http/router.go)                                                                                         |
| Error envelope              | [`middleware/errors.go`](../../backend/internal/http/middleware/errors.go)                                                                   |
| CSRF                        | [`middleware/csrf.go`](../../backend/internal/http/middleware/csrf.go)                                                                       |
| Rate limiter                | [`middleware/ratelimit.go`](../../backend/internal/http/middleware/ratelimit.go)                                                             |
| Session                     | [`service/session`](../../backend/internal/service/session) and [`middleware/session.go`](../../backend/internal/http/middleware/session.go) |
| Client error type           | [`web/src/lib/api/errors.ts`](../../web/src/lib/api/errors.ts)                                                                               |
