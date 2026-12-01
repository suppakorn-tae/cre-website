# Security policies

Rules that ASVS asks the project to write down. The checklist rows that rely on them are in [`asvs-l1.md`](asvs-l1.md).

## Anti-automation

Covers ASVS V6.1.1 and V6.3.1: how sign-in and sign-up are protected against password guessing and credential stuffing, and why an attacker cannot lock a user out for good.

### Rate limits

Every limit is a fixed window counted in Valkey, so all api replicas share one counter ([`ratelimit.go`](../../backend/internal/http/middleware/ratelimit.go)). The window starts at the first request for a key. Past the limit the api answers 429 `rate_limited` with `Retry-After`. Each limit can be changed without a code change through `<NAME>_LIMIT` (requests) and `<NAME>_WINDOW` (a Go duration such as `15m`, or whole days such as `1d`).

| Route | Name | Key | Default |
| --- | --- | --- | --- |
| `POST /auth/login` | `RL_LOGIN_IP` | client IP | 20 per 15 min |
| `POST /auth/login` | `RL_LOGIN_EMAIL` | e-mail in the body | 10 per 15 min |
| `POST /auth/register/start` | `RL_SIGNUP_IP` | client IP | 10 per hour |
| `POST /auth/register/start` | `RL_SIGNUP_EMAIL` | e-mail | 5 per hour |
| `POST /auth/register/verify` | `RL_OTP_IP` | client IP | 30 per 15 min |
| `POST /auth/register/verify` | `RL_OTP_EMAIL` | e-mail | 20 per 15 min |
| `POST /auth/register/resend` | `RL_OTP_RESEND_IP` | client IP | 10 per 15 min |
| `POST /auth/register/resend` | `RL_OTP_RESEND_MAIL` | e-mail | 5 per 15 min |
| `POST /auth/password/forgot` | `RL_RESET_REQ_IP` | client IP | 10 per hour |
| `POST /auth/password/forgot` | `RL_RESET_REQ_EMAIL` | e-mail | 5 per hour |
| `POST /auth/password/reset` | `RL_RESET_VERIFY_IP` | client IP | 20 per 15 min |
| `POST /auth/password/reset` | `RL_RESET_VERIFY_EMAIL` | e-mail | 10 per 15 min |
| Google sign-in routes | `RL_GOOGLE_IP` | client IP | 30 per 15 min |
| `PUT /account/password` | `RL_ACCOUNT_PASSWORD` | account | 10 per 15 min |
| `DELETE /account` | `RL_ACCOUNT_DELETE` | account | 5 per 15 min |
| `DELETE /account/sessions/{id}`, `DELETE /account/sessions/others` | `RL_ACCOUNT_SESSIONS` | account | 30 per 15 min |
| `GET /account/sessions` | `RL_ACCOUNT_SESSIONS_LIST` | account | 120 per 15 min |
| `POST …/reports` | `RL_REPORT_REQUEST` | account | 10 per 10 min |

Where the limits are declared: [`login_routes.go`](../../backend/internal/http/handler/auth/login_routes.go), [`register_handler.go`](../../backend/internal/http/handler/auth/register_handler.go), [`google.go`](../../backend/internal/http/handler/auth/google.go), [`account/routes.go`](../../backend/internal/http/handler/account/routes.go) and [`wire.go`](../../backend/internal/http/wire.go). The test [`TestEveryDeclaredRateLimitIsTested`](../../backend/internal/securitytest/ratelimit_test.go) fails when a new limit has no test.

The client IP is the one Caddy reports (behind the optional Cloudflare proxy, Caddy believes `CF-Connecting-IP` only from Cloudflare's published ranges and a request from any other peer keeps its own address; [`cloudflare_edge_test.sh`](../../deploy/test/cloudflare_edge_test.sh)). The api believes `X-Forwarded-For` only from the proxies in `TRUSTED_PROXIES`: in compose that is Caddy's fixed address on `private-net` as a single /32 (`compose.yaml`, checked by `deploy/test/compose_test.sh`). A client cannot pick its own IP key ([`TestRealIPIgnoresHeaderFromUntrustedPeer`](../../backend/internal/http/router_test.go)), and the api logs a warning at start when `TRUSTED_PROXIES` is empty.

### One-time codes

Sign-up and password-reset codes have 6 random digits, live 10 minutes, are stored only as a salted hash, and are spent on first use. After 5 wrong codes the code is dropped and the user must ask for a new one. A new code can be sent once every 60 seconds ([`register.go`](../../backend/internal/service/auth/register.go), [`reset.go`](../../backend/internal/service/auth/reset.go)).

### No account lockout

* Nothing disables an account after failed attempts. Only an admin can deactivate an account.
* Each limit ends with its window. The per-e-mail login limit means someone who knows a user's e-mail can delay that user's password sign-in by up to 15 minutes at a time while they keep sending requests. The user can still sign in with Google if it is linked, and the password itself is never put at risk. This trade-off is accepted for Level 1.
* A wrong password, an unknown e-mail and a Google-only account get the same answer and take about the same time, so the login form does not reveal which e-mails exist ([`TestLoginFailures`](../../backend/internal/http/handler/auth/login_integration_test.go), [`TestLoginTimingSimilar`](../../backend/internal/service/auth/login_test.go)). Password reset answers the same for every e-mail ([`TestRequestCodeSameAnswerForAnyEmail`](../../backend/internal/service/auth/reset_test.go)).
* If Valkey fails, the limiter lets requests through and logs the error, so a Valkey outage does not lock everyone out ([`TestRateLimitEmptyKeySkipsAndStoreErrorFailsOpen`](../../backend/internal/http/middleware/ratelimit_test.go)).

## Context-specific words

Covers ASVS V6.1.2 and V6.2.11 (Level 2): words an attacker would try first against this site, which no password may contain.

A new password at sign-up, password reset and password change is refused with `password_too_common` (the same answer as for a common password) when it contains one of these words. The check ignores case and drops everything that is not a letter first, so `Con-Risk_Expert2026` counts as `conriskexpert`.

| Word | Why it is on the list |
| --- | --- |
| `conriskexpert` | Production domain |
| `constructionriskexpert`, `constructionrisk`, `riskexpert`, `creexpert` | Product name and its short forms |
| `crewebsite` | Repository and project code name |
| `ความเสี่ยงงานก่อสร้าง`, `ประเมินความเสี่ยง` | The Thai tagline of the product |

`CRE` alone is not on the list: three letters would refuse too many unrelated passwords. The list lives in `ContextWords` in [`common_passwords.go`](../../backend/internal/service/auth/common_passwords.go); change both places together. Tests: `TestContextWordsAreRefused` and `TestContextWordsAreFolded` in [`common_passwords_test.go`](../../backend/internal/service/auth/common_passwords_test.go).

## Dependency remediation

Covers ASVS V15.1.1 and V15.2.1: how fast a vulnerable third-party component must be fixed.

### Where findings come from

* **Go:** `govulncheck` runs in the `backend` job of [`ci.yml`](../../.github/workflows/ci.yml) and fails on any known vulnerability the code can reach. Because `ci-ok` is required, no backend change merges while one is open.
* **Go, npm and GitHub Actions:** Dependabot alerts and grouped security PRs ([`dependabot.yml`](../../.github/dependabot.yml), CONTRIBUTING "Dependabot PRs").
* **npm, on demand:** `pnpm audit --prod`.
* **Docker base images** are not covered by Dependabot; see the last rule below.

### Time frames

Counted from the day the advisory first reaches us through one of the sources above.

| Severity (CVSS or the advisory's own rating) | Fixed or mitigated within |
| --- | --- |
| Critical | 7 days |
| High | 14 days |
| Medium | 30 days |
| Low | 90 days, or the next release if sooner |

* "Mitigated" means the vulnerable code cannot be reached (shown by `govulncheck` or written down in the issue), or a workaround is in place. A real fix still follows within the next time frame.
* If a fix needs a major version that the fixed stack (AGENTS.md) does not allow, open an issue the same day, label it `needs-decision`, and record the mitigation there.

### General updates

Routine version bumps are off on purpose (CONTRIBUTING, "Dependabot PRs"). Apart from security fixes:

* The Go toolchain and Node stay on versions their upstream still supports. Check both at the start of every milestone and before each release.
* Docker base images (`golang`, `node`, `alpine`, `postgres`, `valkey`, `caddy`, `gotenberg`, `rustfs`) are checked once a month for a newer patch release, and updated within the time frames above when their advisories affect us.

## Sign-in and sessions

Covers ASVS V6.1.3, V6.3.4, V6.8.4, V7.1.1, V7.1.2, V7.1.3, V7.4.5 and V7.6.1 (Level 2). The checklist is [`asvs-l2.md`](asvs-l2.md).

### Ways to sign in

There are exactly two ways to sign in, and two ways to prove control of an e-mail address. [`TestRouteInventory`](../../backend/internal/securitytest/coverage_test.go) fails when a route exists that the contract and the security tests do not know, so no other way can appear unnoticed.

| Pathway | Routes | What it proves | Controls |
| --- | --- | --- | --- |
| Password | `POST /auth/login` | Something the user knows | Argon2id, rate limits per IP and per e-mail, the same answer for every failure ([Anti-automation](#anti-automation)) |
| Google | `POST /auth/google/start`, `GET /auth/google/callback` | A Google session for a verified e-mail | Code flow with PKCE, `state` bound to this browser, `nonce`, ID token checked (signature, `iss`, `aud`, `exp`), rate limit per IP |
| Sign-up code | `POST /auth/register/start`, `/verify`, `/resend` | Control of the e-mail at sign-up | 6-digit code, Argon2id hash, 10 minutes, 5 tries, rate limits |
| Reset code | `POST /auth/password/forgot`, `/reset` | Control of the e-mail to set a new password | As the sign-up code; ends every session |

All four end in the same session token, so every signed-in request gets the same checks whichever way the user came in. The app has no second factor (see the open fail V6.3.3 in [`asvs-l2.md`](asvs-l2.md)).

**Google strength (V6.8.4).** The app asks Google for no particular `acr`, `amr` or `auth_time`. It treats a Google sign-in as one factor, the same as a password, and no function needs more. Deleting a Google-only account needs a fresh Google sign-in from the last 5 minutes (`ReauthTTL`).

### Session lifetime

| Setting | Default | Env |
| --- | --- | --- |
| Absolute lifetime, normal sign-in | 12 hours; the cookie also ends when the browser closes | `SESSION_TTL` |
| Absolute lifetime, "keep me logged in" | 30 days | `REMEMBER_TTL` |
| Inactivity timeout, normal sign-in | 30 minutes | `SESSION_IDLE_TIMEOUT` |
| Inactivity timeout, "keep me logged in" | 7 days | `REMEMBER_IDLE_TIMEOUT` |
| Sessions per account | 20; a new sign-in over the limit signs out the one signed in longest ago. Each is listed on the account's devices page. The sign-out of the oldest writes no audit row and gives no notice: that device's next request is a plain 401, as after an idle end | none (constant `MaxDevices`) |

* **Inactivity (V7.3.1).** A session not used for its idle timeout ends: the next request gets 401 and the web app sends the user to log in with a notice. Use moves the deadline at most once a minute, so the session ends between 29 and 30 minutes after its last request. "Keep me logged in" gets 7 days: the user chose to trust that device, and 7 days still ends a forgotten device long before its 30-day lifetime. Each timeout is at least 5 minutes and at most its lifetime ([architecture decisions v2.16][decisions-sessions]).
* **Your devices (V7.5.2).** The account's devices page (`GET /account/sessions`) lists every signed-in device (browser, operating system, network, sign-in time, last use), and signs out any other one, or all others, at once (`DELETE /account/sessions/{id}` or `/others`). Each sign-out writes an audit log row. That row keeps the device data of the sessions it ended (browser, operating system, /24 or /48 network, sign-in time, session ids) in `old_value`, and admins can read it on the audit page (`/admin/audit-log`); the raw User-Agent and the full IP address are never stored for a session.
* The lifetime is absolute: using a session never extends it ([`TestUseDoesNotExtendTheSession`](../../backend/internal/service/session/session_test.go)). A new sign-in, a password change and a change of sign-in method give a new token.
* **Deviation from NIST SP 800-63B (V7.1.1).** 800-63B (revision 3, section 4) asks AAL1 to re-authenticate at least every 30 days whatever the activity, with no inactivity limit, and AAL2 every 12 hours and after 30 minutes of inactivity. The app's sign-in is single-factor (AAL1), and both defaults are within the AAL1 limit. The 30-minute inactivity timeout of a normal sign-in also meets the AAL2 figure; the 7 days of "keep me logged in" is a deliberate choice for a device the user trusts.
* **Parallel sessions (V7.1.2).** An account may be signed in on up to 20 devices at once; a new sign-in over that signs out the one signed in longest ago. Each sign-in has its own token. Log out ends only that one. A password change, a reset, a change of sign-in method, deactivation and deletion end all of them (the session version, [architecture decisions][decisions-sessions]).
* **Google and our session (V7.1.3, V7.6.1).** Google is used only at the moment of sign-in. Our session does not follow Google's: signing out of Google does not end it, and our log out does not sign the user out of Google. Neither side is told about the other's session, and there is no single sign-on or back-channel logout.
* **Ending sessions as an admin (V7.4.5).** Deactivating a user ends all of that user's sessions at once. Reactivation does not bring them back. To end every session of every user, replace `SESSION_SECRET` and restart the api: every token in use stops verifying.

## Business limits

Covers ASVS V2.1.2, V2.1.3 and V2.3.2 (Level 2).

| Limit | Scope | Default | Where set | Test |
| --- | --- | --- | --- | --- |
| Live projects | per account, none for an admin | 3 | `MAX_PROJECTS_PER_USER` (BR-27) | `TestParallelCreatesNeverPassTheLimit` |
| Live versions | per project, none for an admin | 36 | `MAX_VERSIONS_PER_PROJECT` (BR-27) | `TestParallelVersionCreatesNeverPassTheLimit` |
| Report requests | per account | 10 per 10 minutes | `RL_REPORT_REQUEST` | `TestRateLimitOnReportRequests` |
| Sign-in, sign-up and reset requests | per IP and per e-mail | see [Rate limits](#rate-limits) | `RL_*` | `TestRateLimitsOnPublicAuthRoutes` |
| Request body | per request | 16 KiB (auth, account) to 1 MiB (projects) | code | handler tests |
| Request time | per request | 30 seconds | `REQUEST_TIMEOUT` | `TestTimeoutReturns504` |
| Report jobs running | whole app | per worker queue | `WORKER_REPORTS_CONCURRENCY`, `REPORT_TIMEOUT` (5 minutes) | `TestLoadWorkerJobLimits` |
| Research exports running | whole app, admins only | per worker queue | `WORKER_EXPORTS_CONCURRENCY`, `EXPORT_TIMEOUT` (25 minutes) | `TestLoadWorkerJobLimits` |

Rules that tie fields together (V2.1.2) are in the requirements: the project fields table (end date after start date, "other" island or type needs a name), BR-10 and BR-11 (only the latest version can change), BR-19 (a strategy only for an H or VH result) and BR-24. The OpenAPI contract carries the per-field rules.

## Costly functions

Covers ASVS V15.1.3 and V15.2.2 (Level 2).

| Function | Why it is costly | How availability is kept |
| --- | --- | --- |
| PDF report | Chromium render in Gotenberg | Asynchronous job on the `reports` queue, so the request returns 202 at once. Per-account rate limit. One current PDF per version is reused while its inputs are unchanged. `REPORT_TIMEOUT` per job. |
| Research export (ZIP) | Reads every project | Admins only. Asynchronous on its own `exports` queue with `EXPORT_TIMEOUT`. The ZIP lives 7 days. |
| Sign-in, sign-up, reset, password change | Argon2id (19 MiB, two passes) per attempt | Rate limits per IP, e-mail or account, so one client cannot queue up hash work. |
| Dashboard, compare, trend | Reads all of a user's results | Only the caller's own rows. Results are stored at submit and never recalculated on read. |

No request waits for a job. A request that takes longer than `REQUEST_TIMEOUT` gets 504 before Caddy or the browser give up. Stuck and stale jobs are failed by the sweeper (`JOB_STUCK_MARGIN`, `JOB_QUEUED_MAX_AGE`).

## Data classification

Covers ASVS V14.1.1, V14.1.2 and V14.2.4 (Level 2).

| Level | Data | Stored | Protection |
| --- | --- | --- | --- |
| **Secret** | Passwords, sign-up and reset codes | Argon2id hash only (Postgres, Valkey) | Never logged ([`TestLogsCarryNoSecretsOrPersonalData`](../../backend/internal/securitytest/asvs_l2_test.go)), never returned. Codes live 10 minutes. |
| **Secret** | Session tokens, CSRF token, Google `state`, `nonce` and PKCE verifier | Cookies; Valkey keeps only a SHA-256 hash of a revoked token | `HttpOnly` (except the CSRF token, by design), `Secure`, `__Host-`. Never logged. The session JWT payload is only encoded, so it holds only the account id, the session version, the expiry and a random id. |
| **Secret** | Server keys: `SESSION_SECRET`, database, S3, SMTP and Google client secrets | Env file on the host | See [Keys and cryptography](#keys-and-cryptography). |
| **Personal** | E-mail address, Google subject id | Postgres | Owner and admins only. Removed when the account is deleted (BR-13). Not in logs or in the research export (BR-14). |
| **Personal (pseudonymous)** | Account id, pseudonym, organisation, client IP | Postgres; the IP in logs and the audit log | The export uses the pseudonym only. Logs name the account by id, never by e-mail. |
| **Confidential** | Projects, versions, answers, results, reports | Postgres, S3 (PDF) | Owner only; admins see counts only (BR-21). Soft delete keeps the data for research (BR-12). Downloads are `no-store` attachments. |
| **Internal** | Admin settings, advice, thresholds, audit log | Postgres | Admins only. The audit log is append-only. |
| **Public** | Catalogue, islands, project types | Postgres | Signed-in users. |

All traffic from the browser is TLS (HSTS). Traffic between the containers is TLS too, checked against the internal CA ([deploy runbook](../runbooks/deploy-reference.md#internal-tls)). Postgres and object storage are not encrypted at rest by the app; that is left to the host disk. Retention: accounts until deleted, project data kept (BR-12, BR-13), exports 7 days, codes 10 minutes. Logs are described under [Log inventory](#log-inventory).

## Keys and cryptography

Covers ASVS V11.1.1 and V11.1.2 (Level 2).

### Inventory

| Key or algorithm | Used for | Where it lives | Who holds it | May not be used for |
| --- | --- | --- | --- | --- |
| `SESSION_SECRET` (at least 32 bytes), HMAC-SHA256 | Signing session tokens | Env file of the host; a file in the api (compose secret) | api only | Anything else. No other token is signed with it. |
| Argon2id (m=19 MiB, t=2, p=1, 16-byte salt) | Passwords, sign-up and reset codes | Parameters stored in each hash | api | |
| SHA-256 | Revoked-token keys in Valkey | | api | Password or code storage |
| Google's RSA keys (RS256), from Google's JWKS | Verifying Google ID tokens | Fetched and cached by the api | Google | |
| `GOOGLE_CLIENT_SECRET` | The token request to Google | Env file of the host; a file in the api (compose secret) | api | |
| CSPRNG (`crypto/rand`, Web Crypto) | Token ids, CSRF tokens, CSP nonces, `state`, `nonce`, PKCE, salts, codes, pseudonyms | | | |
| TLS certificates (Let's Encrypt, ACME) | HTTPS for the site | Caddy's data volume | Caddy | |
| Database and SMTP credentials, the RustFS root key | Service access | Env file of the host; files in the containers that need them (compose secrets) | The container that needs it | |
| Valkey, Gotenberg and RustFS app credentials | Service access | The `keys` volume, one folder per service | The service and its client | |

The app does no encryption of its own: no AES, no RSA signing, no key pairs.

### Key management

* **Create:** `deploy/init-env.sh` makes every secret from the system CSPRNG on the host. Nothing is a default value ([`init_env_test.sh`](../../deploy/test/init_env_test.sh)).
* **Store and share:** secrets from outside stay in the host env file, and the internal service credentials in the `keys` volume, both readable only by root. They reach each container as files (mode 0400), never as environment variables, and each container gets only its own ([`compose.yaml`](../../deploy/compose/compose.yaml), checked by [`compose_test.sh`](../../deploy/test/compose_test.sh)). A shared secret is held by at most two parties (a service and its client). This is a file-based store, not a vault server; see V13.3.1 in [`asvs-l2.md`](asvs-l2.md).
* **Rotate:** `SESSION_SECRET` when someone who knew it leaves or when it may have leaked. Rotating it signs every user out. Database, S3 and SMTP credentials and the Google client secret: rotate at the provider, update the env file, restart. There is no fixed period; rotation follows a leak or a change of people, as NIST SP 800-57 allows for symmetric keys whose exposure is limited.
* **Destroy:** remove the value from the env file and from the provider, and run `deploy/backup/deploy.sh up -d`; it recreates the services whose secrets changed. The internal credentials are replaced with `keys rotate` ([deploy runbook](../runbooks/deploy-reference.md#rotate-the-internal-credentials)).
* **Agility:** the Argon2id parameters are read from each stored hash, so they can be raised without a migration (old hashes keep working). Changing the session algorithm is a code change that signs everyone out.

## Log inventory

Covers ASVS V16.1.1, V16.2.3 and V16.2.5 (Level 2).

| Layer | What is logged | Format | Where it goes | Kept |
| --- | --- | --- | --- | --- |
| api | One line per request: time, request id, method, path (no query string), status, duration, client IP, account id when signed in. Errors with their cause. Panics with the stack. | JSON (`log/slog`), UTC time with offset | stdout of the container; in production the host journal (tag `cre.<container>`), and a separate log host when forwarding is on | Production: the journal retention set by `deploy/logs/setup.sh journald` (90 days by default, at most 2 GB), also after the container is recreated. Dev: until the container is recreated |
| worker | Job failures and clean-up, with the job id | JSON (`log/slog`) | stdout of the container | As above |
| Caddy | Its own start-up and certificate messages (no access log) | JSON | stdout of the container | As above |
| Audit log | Every admin action (BR-20): admin id, action, target, old and new value, request id, client IP | Postgres table `audit_log`, append-only for the app role | Postgres, and its backups | With the database |

* **Never logged:** passwords, sign-up and reset codes, session and CSRF tokens, e-mail addresses, request bodies, query strings. [`TestLogsCarryNoSecretsOrPersonalData`](../../backend/internal/securitytest/asvs_l2_test.go) runs a whole sign-up, sign-in, change, reset and log out at debug level and checks this.
* **Security events:** every authentication and authorisation outcome is on the request line through its path and status (401, 403, 404, 422, 429). The audit log holds admin actions.
* **Access:** container logs can be read only by root and the groups journald gives access to on the host (`systemd-journal`, and `adm` or `wheel` by distribution; `docker logs`, `journalctl`). The audit log can be read only by admins, through `/admin/audit-log`.
* **Separate system:** `deploy/logs/setup.sh forward` sends the app's log lines to a separate log host over TLS, with a disk queue. It is off until a log host is chosen (the open fail V16.4.3); the apps still write only to stdout.

## Communication

Covers ASVS V13.1.1 and V13.2.4 (Level 2). Networks are in [architecture decisions][decisions-network].

| From | To | Protocol | Why |
| --- | --- | --- | --- |
| Browser | Caddy | HTTPS (HSTS) | Every page and api call. The browser talks to no other host, except the top-level redirect to Google at sign-in. |
| Caddy | web, api | HTTPS on `private-net`, checked against the internal CA | Reverse proxy |
| web | api | HTTPS on `private-net`, checked against the internal CA | Pages that load data on the server |
| api | Google (`accounts.google.com`, `oauth2.googleapis.com`, `www.googleapis.com`) | HTTPS on `egress-net` | Sign-in with Google |
| api | Brevo SMTP relay | SMTP with STARTTLS required on `egress-net` | Sign-up and reset codes |
| api, worker | Postgres, Valkey, RustFS (S3) | TLS on `private-net` (Postgres `verify-full`, `rediss://`, HTTPS), checked against the internal CA | Data, queue and short-lived state, report files |
| worker | Gotenberg | HTTPS on `private-net`, checked against the internal CA, with basic auth | PDF rendering |
| backup (optional) | Off-site S3 bucket | HTTPS on `egress-net` | Backups |

No user can make the backend connect to a place of their choice: every destination comes from configuration, and no request field becomes a URL or a host. Only the api and the optional backup are on `egress-net`; the worker, web and Gotenberg cannot reach the internet ([`compose_test.sh`](../../deploy/test/compose_test.sh) checks it).

[decisions-sessions]: ../specs/architecture/cre-architecture-decisions.md#accounts-sign-in-sessions
[decisions-network]: ../specs/architecture/cre-architecture-decisions.md#networking--routing
