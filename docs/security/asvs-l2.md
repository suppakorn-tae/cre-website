# OWASP ASVS Level 2 checklist

**Standard:** OWASP Application Security Verification Standard **5.0.0** (released 30 May 2025). Requirement IDs and levels come from the official list in the release, [`OWASP_Application_Security_Verification_Standard_5.0.0_en.csv`](https://github.com/OWASP/ASVS/blob/v5.0.0_release/5.0/docs_en/OWASP_Application_Security_Verification_Standard_5.0.0_en.csv) (tag `v5.0.0_release`), read on 29 Nov 2026. Level 2 adds 183 requirements to the 70 of Level 1. This file lists only those 183, with a short paraphrase of each (read the standard for the full text). The Level 1 rows are in [`asvs-l1.md`](asvs-l1.md); a Level 2 application must meet both.

**Scope:** the same as Level 1: the api, worker and migrate binaries (`backend/`), the web app (`web/`), the OpenAPI contract and the production deploy config (`deploy/compose/`). Checked on 29 Nov 2026 against `main` plus the fix PRs linked below.

The rules ASVS asks us to write down are in [`policies.md`](policies.md). The Top 10 view is in [`owasp-top-10.md`](owasp-top-10.md).

## Summary

| Status | Rows |
| --- | ---: |
| Pass | 130 |
| &nbsp;&nbsp;of which Pass (code and test) | 108 |
| &nbsp;&nbsp;of which Pass (absence) | 8 |
| &nbsp;&nbsp;of which Pass (review) | 14 |
| Fail | 2 |
| N/A | 51 |
| **Total** | **183** |

### Open fails

Each one needs a product or infra decision, so it is not fixed here. Each has a comment on IO-287 saying why. V6.3.3 (no MFA) is an accepted risk, decided by the product owner 29 Nov 2026: it stays Fail and is not planned.

| ID | What is missing | Why it is not fixed here |
| --- | --- | --- |
| V6.3.3 | No second factor | Accepted risk, decided by the product owner 29 Nov 2026 (NFR-02 asks for none) |
| V16.4.3 | Logs stay on the app host | Ready but off: `deploy/logs/setup.sh forward` ships them over TLS ([#345][pr345]), but no log host is chosen yet (a second machine or a log service) |

### Fixed in this issue (IO-287)

Each fix is its own PR, with a comment on IO-287.

| ID | Fix | PR |
| --- | --- | --- |
| V3.4.3 | The page CSP has `base-uri 'none'` (was `'self'`) | [#312][pr312] |
| V6.1.2, V6.2.11 | Passwords that contain the product name, domain or tagline are refused; the list is documented (the `password_too_common` text in `contracts/` now says so) | [#313][pr313] |
| V6.5.2 | Sign-up and reset codes are stored with Argon2id (were salted SHA-256) | [#315][pr315] |
| V7.4.3 | Linking or unlinking Google ends every other session | [#318][pr318] |
| V6.3.8, V6.6.3 (no row changes) | A wrong reset code answers `otp_invalid` and takes the same time (one Argon2id hash, same 5-try lock) whether or not the e-mail has an account; `otp_expired` is gone from `POST /auth/password/reset`. Sign-up verify keeps `no_pending_signup`, because sign-up start already says `email_taken` and the web app needs the answer to restart | [#327][pr327] |
| V15.3.2 | The Google and Gotenberg clients no longer follow redirects | [#319][pr319] |
| V3.4.6, V4.1.2, V13.4.4, V14.3.2 | Caddy: `frame-ancestors` on every response, HTTPS redirect for pages only, no TRACE, `no-store` on the api | [#322][pr322] |
| V15.1.2 | Every release run builds a CycloneDX SBOM and attaches it to the release | [#323][pr323] |
| V16.2.1 | The request log line names the signed-in account | [#324][pr324] |
| V13.2.1, V13.2.2, V13.3.1 | Valkey ACL users per service, Gotenberg basic auth, a least-privilege RustFS user for the app; secrets as files, never in a container's configured environment | [#341][pr341] |
| V12.3.1, V12.3.3, V12.3.4 | TLS on every hop between containers, checked against an internal CA limited to the service names | [#347][pr347] |
| V7.5.1 | Linking and unlinking Google ask for the current password (Tae approved on IO-287); the check is logged | this change |
| V7.3.1 | Idle timeout: 30 minutes, or 7 days with "keep me logged in" (`SESSION_IDLE_TIMEOUT`, `REMEMBER_IDLE_TIMEOUT`) | [#348][pr348], [#346][pr346] |
| V7.5.2 | A devices page lists every signed-in device and signs out one or all others, with an audit row | [#348][pr348], [#346][pr346] |
| V2.1.3, V6.1.3, V7.1.x, V11.1.x, V13.1.1, V14.1.x, V15.1.3, V16.1.1 | Sign-in and sessions, business limits, costly functions, data classification, keys, log inventory and communication written down in [`policies.md`](policies.md) | this change |

New tests in this change: [`asvs_l2_test.go`][l2-test] (sessions end on password change, re-authentication for sensitive actions, no lockout, long passwords, no secrets or personal data in logs, download headers and access, mass assignment) and `TestUseDoesNotExtendTheSession` in [session_test.go][session-test] (absolute lifetime).

## How to read the rows

The same statuses as [`asvs-l1.md`](asvs-l1.md#how-to-read-the-rows):

* **Pass:** the evidence names the code and the test or CI check that proves it. Test names in backticks are Go, Vitest or Playwright tests in the linked file.
* **Pass (review):** met, but no automated test is reasonable; the row says why. These are listed under [Gaps](#gaps).
* **Pass (absence):** the requirement asks for something not to exist. The evidence is a command that shows it is absent; run it from the repo root.
* **Fail:** not met. The row says why, and IO-287 has a comment.
* **N/A:** the feature the requirement is about does not exist in this app.

A row marked "fixed in #n" passes once that PR is merged. Integration tests (`_integration_test.go` files and the `securitytest` package) need Docker and run in CI.

## V1 Encoding and Sanitization

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V1.1.1 | Input is decoded into its canonical form once, before validation | Pass (review) | Request bodies are decoded once by `encoding/json` into typed structs, and path and query values once by `net/http` and chi; no code decodes a value again after it was validated. No test can show the absence of a second decode. |
| V1.1.2 | Output is encoded as the last step, or by the interpreter itself | Pass | React escapes at render, Go `html/template` escapes the PDF report when it runs (`TestRenderEscapesUserText` in [report_test.go][report-tmpl-test]), `encoding/json` encodes every JSON answer, and download names are encoded when the header is written (`TestReportDownloadHeadersAndAccess` in [asvs_l2_test.go][l2-test]). |
| V1.2.6 | LDAP injection is prevented | N/A | No LDAP. |
| V1.2.7 | XPath injection is prevented | N/A | No XPath; the app parses no XML (L1 V1.5.1). |
| V1.2.8 | LaTeX processors are configured safely | N/A | No LaTeX in the app. PDFs are HTML rendered by Gotenberg. (The spec PDFs in `docs/` are built in CI from our own files only.) |
| V1.2.9 | Regular expressions built from data escape metacharacters | Pass (absence) | No regular expression is built from user data. Check: `grep -rnE "regexp\.(Must)?Compile\(" backend --include=*.go \| grep -v _test.go` shows only constant patterns, and `grep -rn "new RegExp(" web/src \| grep -v "\.test\."` finds nothing. |
| V1.3.3 | Data passed to a dangerous context is sanitised first (safe characters, length) | Pass | Search text is escaped for `LIKE` (`TestLikePattern` in [projects_internal_test.go][projects-test]); a mail subject with a line break is refused (`TestSendRejectsBadInput` in [mailer_test.go][mailer-test]); every text field has a length limit in the contract and the services (`TestValidate`, `TestStartValidation`). |
| V1.3.4 | User SVG is sanitised | N/A | The app accepts no files, so no SVG. |
| V1.3.5 | User Markdown, CSS, XSL or BBCode is sanitised or disabled | N/A | All user input is plain text; nothing is rendered as markup. |
| V1.3.6 | Server-side request forgery is prevented with allow lists | Pass (absence) | The backend calls only destinations from its configuration (Google issuer, Gotenberg, S3, SMTP); no request field becomes a URL or a host. The PDF HTML is our own template and sends no URL to Gotenberg. See [policies.md, Communication][policies-comm]. Check: `grep -rn "http.NewRequest" backend/internal --include=*.go \| grep -v _test.go` lists only the Google OIDC and Gotenberg clients, both built from config. |
| V1.3.7 | Templates are never built from untrusted input | Pass | The report and e-mail templates are embedded constants; user text is only data passed to them (`TestRenderEscapesUserText` in [report_test.go][report-tmpl-test]). |
| V1.3.8 | JNDI injection is prevented | N/A | No Java, no JNDI. |
| V1.3.9 | Content sent to memcache is sanitised | Pass (review) | The only cache is Valkey. Keys are built from ids, SHA-256 hashes or a normalised e-mail, and the client sends every argument length-prefixed (RESP), so a value cannot become a command. No test sends hostile keys. |
| V1.3.10 | Format strings are not built from untrusted data | Pass | Go `fmt` calls use constant format strings; the `printf` check of `go vet`, which flags a non-constant format string, runs in golangci-lint in [ci.yml][ci]. |
| V1.3.11 | Mail input is sanitised against SMTP or IMAP injection | Pass | The recipient is parsed with `net/mail`, a subject with CR or LF is refused, and the body is base64 ([mailer.go][mailer]; `TestSendRejectsBadInput` in [mailer_test.go][mailer-test]). |
| V1.4.1 | Memory-safe strings and copies prevent overflows | Pass (absence) | Go and TypeScript are memory-safe and the app uses no `unsafe` and no cgo. Check: `grep -rnE '"unsafe"\|import "C"' backend --include=*.go` finds nothing. |
| V1.4.2 | Integer overflows are prevented by sign, range and input checks | Pass | Every number has a range in the contract and in the services: answers (`TestValidateAnswers` in [answers_test.go][answers-test]), project value and progress (`TestValidate` in [projects_internal_test.go][projects-test]). The `gosec` integer-conversion check (G115) runs in [ci.yml][ci]. |
| V1.4.3 | Freed memory is never used again | N/A | Garbage-collected languages only; no manual memory management. |
| V1.5.2 | Deserialisation of untrusted data is safe (allow-listed types) | Pass | Only `encoding/json` into fixed structs; no gob, YAML or other formats from users. Unknown fields are refused on the auth routes ([login.go][login-h]) and ignored elsewhere, and cannot change other fields (`TestMassAssignmentChangesNothingElse` in [asvs_l2_test.go][l2-test]). |

## V2 Validation and Business Logic

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V2.1.2 | Documentation says how combined data items are checked for consistency | Pass | [policies.md, Business limits][policies-limits] points to the project fields table and BR-10, BR-11, BR-19 and BR-24 in the requirements; the contract carries the per-field rules ([openapi.yaml][openapi]). |
| V2.1.3 | Business limits are documented, per user and for the whole app | Pass | [policies.md, Business limits][policies-limits] (added in this change). |
| V2.2.3 | Combinations of related data are checked against the rules | Pass | The end date must be after the start date, and "other" needs a name (`TestValidate` in [projects_internal_test.go][projects-test]); each answer must fit its indicator type (`TestValidateAnswers`); a strategy is accepted only for an H or VH result (BR-19). |
| V2.3.2 | Business limits are enforced as documented | Pass | `TestParallelCreatesNeverPassTheLimit` and `TestProjectLimitFollowsTheConfiguredValue` in [projects_integration_test.go][projects-int], `TestParallelVersionCreatesNeverPassTheLimit` in [versions_integration_test.go][versions-int], and the rate-limit tests in [ratelimit_test.go][sectest-rl]. |
| V2.3.3 | Business operations run in transactions: all or nothing | Pass | `dal.WithTx` wraps every multi-step write ([tx.go][tx]; [tx_test.go][tx-test]); audit rows commit with the change ([audit.go][audit]). `TestUpsertRejectsInvalidAndUnknownWithoutWriting` in [answers_integration_test.go][answers-int] shows a rejected batch writes nothing. |
| V2.3.4 | Limited resources cannot be double-booked (locking) | Pass | Project creates lock the owner row before counting ([projects.sql][projects-sql]; `TestParallelCreatesNeverPassTheLimit`). Version numbers stay distinct under parallel creates (`TestConcurrentCreatesGetDistinctNumbers`), and a reset code works once (`TestResetConcurrentSameCodeSucceedsOnce`). |
| V2.4.1 | Anti-automation protects against excessive calls (exfiltration, junk data, cost) | Pass | Rate limits on sign-in, sign-up and reset per IP and e-mail, per account on password change, deletion and report requests ([ratelimit_test.go][sectest-rl]); project and version caps (V2.3.2); exports are admin only; request bodies are size-capped. See [policies.md, Costly functions][policies-costly]. |

## V3 Web Frontend Security

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V3.3.2 | Each cookie has a SameSite value that fits its purpose | Pass | Session, CSRF and Google flow cookies are `SameSite=Lax`: Lax is needed for the Google callback, a top-level navigation back from Google, and every mutation also needs the CSRF token. `TestCookies` in [session_test.go][session-test], `TestCSRFCookie` in [csrf_test.go][csrf-test], `TestGoogleSignupFlow` in [google_test.go][google-h-test]. |
| V3.3.3 | Cookies use the `__Host-` prefix unless shared with other hosts | Pass | Every cookie the api sets is `__Host-` in production (L1 V3.3.1, same tests). |
| V3.3.4 | Cookies that scripts do not need are `HttpOnly`; the session token travels only in `Set-Cookie` | Pass | The session and Google flow cookies are `HttpOnly` (`TestCookies`, `TestGoogleSignupFlow`). The token is never in a response body: `AuthSession` in the contract has no token field ([auth.yaml][auth-yaml]). The CSRF cookie is readable on purpose (double submit); it is not a session token. |
| V3.4.3 | A Content-Security-Policy with `object-src 'none'`, `base-uri 'none'` and nonces or an allow list | Pass | Nonce-based policy on every page with `object-src 'none'` and `base-uri 'none'` ([csp.ts][csp]; [csp.test.ts][csp-test]; [security-headers.spec.ts][headers-spec]). `base-uri` was `'self'`: fixed in [#312][pr312]. `script-src` has no `unsafe-inline`. `style-src-attr 'unsafe-inline'` stays for `style=""` attributes only (Radix positions, chart widths): they cannot carry a nonce and cannot run script, as [csp.ts][csp] notes. |
| V3.4.4 | Every response has `X-Content-Type-Options: nosniff` | Pass | Caddy sets it on the whole site ([Caddyfile.prod][caddy-prod]; [caddyfile_test.sh][caddy-test]; [security-headers.spec.ts][headers-spec]). |
| V3.4.5 | A referrer policy stops sensitive data leaking in `Referer` | Pass | `Referrer-Policy: strict-origin-when-cross-origin` on every response (same files). |
| V3.4.6 | Every response uses CSP `frame-ancestors` so it cannot be framed by default | Pass | Pages and the api send their own policy with `frame-ancestors 'none'`; every other response (static files, icons) gets `frame-ancestors 'none'` from Caddy. Before, static files had only the obsolete `X-Frame-Options`: fixed in [#322][pr322] (`caddyfile_test.sh`, and "static files cannot be framed" in [security-headers.spec.ts][headers-spec]). |
| V3.5.4 | Separate applications live on separate hostnames | N/A | One application on one hostname; the admin area is part of it and guarded by role (L1 V8.2.1). |
| V3.5.5 | `postMessage` messages from untrusted origins or with bad syntax are discarded | Pass (absence) | The app listens for no messages. Check: `grep -rnE "addEventListener\(['\"]message\|onmessage" web/src` finds nothing. |
| V3.7.1 | Only supported, secure client-side technologies | Pass (absence) | No plugins, applets or Flash. Check: `grep -rniE "<(object\|embed\|applet)" web/src` finds nothing. |
| V3.7.2 | Automatic redirects to other hosts only go to an allow list | Pass | The only off-site redirect is to Google: the URL is built by the api from the configured issuer ([oidc.go][oidc]; `TestAuthURLCarriesPKCEStateAndNonce`). The callback sends the browser only to fixed pages of `PUBLIC_BASE_URL` (`googleReturn` in [google.go][google-h]; `TestGoogleCallbackRejects`). |

## V4 API and Web Service

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V4.1.2 | Only browser-facing endpoints redirect HTTP to HTTPS; APIs do not | Pass | On plain HTTP, Caddy redirects pages with 308 and answers `/api/*` with 403. Before, Caddy's automatic redirect covered the api too: fixed in [#322][pr322] (checks in [caddyfile_test.sh][caddy-test]). |
| V4.1.3 | Headers set by an intermediary (such as `X-Forwarded-For`) cannot be overridden by the user | Pass | The api believes `X-Forwarded-For` only from `TRUSTED_PROXIES` (`TestRealIPIgnoresHeaderFromUntrustedPeer` in [router_test.go][router-test]) and ignores a client `X-Request-Id` ([base.go][base]). Caddy replaces client `X-Forwarded-*` headers with its own. |
| V4.2.1 | Every component finds HTTP message boundaries the same way (no request smuggling) | Pass (review) | Caddy and the api are both Go `net/http`, which rejects a request with both `Content-Length` and `Transfer-Encoding` and follows RFC 9112. No test sends smuggling payloads; the proposed ZAP active scan would (see [Gaps](#gaps)). |
| V4.3.1 | GraphQL query depth and cost are limited | N/A | No GraphQL. |
| V4.3.2 | GraphQL introspection is off in production | N/A | No GraphQL. |
| V4.4.2 | The WebSocket handshake checks `Origin` | N/A | No WebSockets. |
| V4.4.3 | Dedicated WebSocket tokens follow the session rules | N/A | No WebSockets. |
| V4.4.4 | WebSocket tokens come from the authenticated HTTPS session | N/A | No WebSockets. |

## V5 File Handling

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V5.1.1 | Documentation sets file types, extensions and sizes for each upload | N/A | No upload feature. Downloads are described in V5.4. |
| V5.2.3 | Compressed uploads are checked for unpacked size and file count | N/A | No uploads. The export ZIP is made by the app, never accepted. |
| V5.4.1 | User-supplied file names are ignored, and the response names the file in `Content-Disposition` | Pass | The server builds the name (`report-<nickname>-v<n>.pdf`, the export name) and ignores anything the request sends: `TestReportDownloadHeadersAndAccess` passes `?filename=../../evil.html` and gets the server name ([asvs_l2_test.go][l2-test]; also [reports_test.go][reports-h-test]). |
| V5.4.2 | Served file names are encoded (RFC 6266) | Pass | `mime.FormatMediaType` quotes the name, and uses RFC 2231 encoding for non-ASCII ([reports.go][reports-svc]; `TestReportDownloadHeadersAndAccess`). |
| V5.4.3 | Files from untrusted sources are virus-scanned before serving | N/A | The app serves only files it made itself from its own templates and data (PDF report, export ZIP). Nothing from outside is served. |

## V6 Authentication

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V6.1.2 | A list of context-specific words is documented | Pass | [policies.md, Context-specific words][policies-ctx]: domain, product names, code name and Thai tagline. Added in [#313][pr313]. |
| V6.1.3 | Every authentication pathway is documented with its controls and strength | Pass | [policies.md, Ways to sign in][policies-signin] (added in this change). |
| V6.2.9 | Passwords of at least 64 characters are allowed | Pass | Up to 128 characters at sign-up, reset and change. `TestLongPasswordsAreAccepted` in [asvs_l2_test.go][l2-test] signs up with 64, 100 and 128 characters, refuses 129, and changes a password to 128. |
| V6.2.10 | Passwords stay valid until compromised or changed; no periodic rotation | Pass (absence) | Nothing expires a password. Check: `grep -rniE "password_(expires\|changed_at)\|must_change" backend/migrations backend/internal` finds nothing. |
| V6.2.11 | The context-specific word list is used to block easy passwords | Pass | Sign-up, reset and change refuse a password containing a listed word (`TestContextWordsAreRefused` in [common_passwords_test.go][common-test]). Added in [#313][pr313]. |
| V6.2.12 | New passwords are checked against a set of breached passwords | Pass | The embedded list is the top of the NCSC 100k list, which comes from the Have I Been Pwned breach corpus ([common_passwords.go][common]); sign-up, reset and change refuse a match (L1 V6.2.4 tests). The app makes no online breach lookup. |
| V6.3.3 | Multi-factor authentication, or a documented reason and mitigations | Fail | No second factor. Accepted risk, decided by the product owner 29 Nov 2026. NFR-02 asks for none, and adding one (TOTP or passkeys) would need its own UI and recovery flow. Mitigations in place: rate limits, breached and context word lists, Argon2id, sessions ended on every credential change, a 30-minute idle timeout and the devices page (V7.3.1, V7.5.2). Comment on IO-287. |
| V6.3.4 | There are no undocumented authentication pathways | Pass | The four pathways are listed in [policies.md, Ways to sign in][policies-signin]; `TestRouteInventory` in [coverage_test.go][sectest-cov] fails for any route outside the contract or the security tests. |
| V6.4.3 | Password reset does not bypass MFA | N/A | No MFA (V6.3.3). |
| V6.4.4 | A lost MFA factor needs identity proofing like enrolment | N/A | No MFA. |
| V6.5.1 | Lookup secrets, out-of-band codes and TOTPs work only once | Pass | No MFA; applied to the e-mail codes. A reset code works once even in parallel (`TestResetConcurrentSameCodeSucceedsOnce` in [reset_test.go][reset-test]); a sign-up code creates one account (`TestStartThenVerifyCreatesAccountOnlyAfterOTP`). |
| V6.5.2 | Low-entropy secrets are stored with a password hash and a 32-bit salt | Pass | E-mail codes are stored as Argon2id with a 16-byte random salt (`TestOTPHashIsSaltedArgon2id` in [register_test.go][register-test]). They were salted SHA-256 before: fixed in [#315][pr315], which also matches NFR-02. |
| V6.5.3 | Codes and seeds come from a CSPRNG | Pass | `NewOTP` uses `crypto/rand` ([register_crypto.go][crypto]; `TestOTPAndPseudonymShape`). |
| V6.5.4 | Out-of-band codes have at least 20 bits of entropy | Pass | Six uniformly random digits (about 20 bits), and only 5 tries per code ([register_crypto.go][crypto]). |
| V6.5.5 | Out-of-band codes live at most 10 minutes | Pass | 10 minutes (`TestCodeExpiresAfterTenMinutes` in [register_test.go][register-test]). |
| V6.6.1 | Phone or SMS codes only with a verified number, and safer options offered | N/A | No phone or SMS. |
| V6.6.2 | An out-of-band code is bound to the request it was made for | Pass | The stored hash covers the e-mail, so a code works only for its own sign-up or reset (`TestOTPAndPseudonymShape` checks another e-mail fails); a new code replaces the old one. |
| V6.6.3 | Code-based out-of-band checks are rate limited | Pass | Per IP and per e-mail on verify and reset (`TestRateLimitsOnPublicAuthRoutes` in [ratelimit_test.go][sectest-rl]), and 5 wrong codes drop the code (`TestSixthWrongCodeInvalidatesPendingSignup`). |
| V6.8.1 | With several identity providers, one cannot spoof a user of another | N/A | One identity provider (Google). A Google account is matched by its `sub`; a first Google sign-in with the verified e-mail of an existing account links that account (FR-09). |
| V6.8.2 | Signatures on authentication assertions are always checked | Pass | RS256 against Google's keys; unsigned or badly signed tokens fail (`TestVerifyRejects` in [oidc_test.go][oidc-test]). |
| V6.8.3 | SAML assertions are used once | N/A | No SAML. |
| V6.8.4 | Required IdP strength is checked, or a documented fallback assumes the weakest | Pass | Documented in [policies.md, Ways to sign in][policies-signin]: a Google sign-in counts as one factor and no function needs more. |

## V7 Session Management

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V7.1.1 | Inactivity and absolute timeouts are documented, with any deviation from NIST SP 800-63B | Pass | [policies.md, Session lifetime][policies-session] (added in this change). |
| V7.1.2 | The number of parallel sessions and what happens at the limit are documented | Pass | [policies.md, Session lifetime][policies-session]: at most 20 per account (the oldest is signed out by a new sign-in), one token per sign-in. `TestOldestSessionEndsPastTheDeviceLimit` in [registry_safety_test.go][registry-safety-test]. |
| V7.1.3 | Federated session lifetimes and termination are documented | Pass | [policies.md, Session lifetime][policies-session]: Google is used only at sign-in; the sessions are independent. |
| V7.3.1 | An inactivity timeout forces re-authentication | Pass | Fixed in [#348][pr348]: a session not used for 30 minutes (7 days with "keep me logged in") gets 401 from the api. `TestIdleSessionEnds`, `TestRememberedSessionHasLongerIdle`, `TestUseExtendsIdleNotLifetime` and `TestTouchWritesAtMostOncePerMinute` in [registry_test.go][registry-test]; `TestAuthenticateFailsClosedWhenTheRegistryIsDown` in [registry_safety_test.go][registry-safety-test]; `TestSessionIdleTimeoutEndsSession` (real Valkey expiry) in [sessions_integration_test.go][sessions-int]; the range check in `TestLoadAPIRejectsBadIdleTimeout` ([config_test.go][config-test]). [policies.md, Session lifetime][policies-session]. The web app sends the user to log in with a Thai notice ([#346][pr346]): `SessionExpiryWatch` in [sessions-page.test.tsx][sessions-page-test] (a 401 in a signed-in page, once), the guard redirect to `/login?expired=1` (`guard.test.ts`), and the compose e2e [sessions.spec.ts][sessions-spec] (the second browser gets 401 and lands on the notice). |
| V7.3.2 | An absolute maximum lifetime forces re-authentication | Pass | 12 hours, or 30 days with "keep me logged in"; using the session never extends it (`TestUseDoesNotExtendTheSession` and `TestExpiryAndLifetimes` in [session_test.go][session-test]). |
| V7.4.3 | After a factor changes, other sessions can be (or are) ended | Pass | Password change and reset end every other session (`TestPasswordChangeEndsEveryOtherSession` in [asvs_l2_test.go][l2-test]; `TestPasswordResetEndsOtherSessions`). Linking or unlinking Google did not: fixed in [#318][pr318] (`TestGoogleLinkAndUnlinkEndOtherSessions` in [google_test.go][google-h-test]). |
| V7.4.4 | Every signed-in page has an easy, visible log out | Pass | The account menu in [AppShell.tsx][appshell] has log out, and both signed-in layouts (`(app)` and `(admin)`) use the shell; "log in, then log out" in [login.spec.ts][login-spec]. |
| V7.4.5 | Admins can end the sessions of one user or of all users | Pass | One user: deactivate (`TestDeactivateEndsSessionAndReactivate` in [users_integration_test.go][admin-users-test]; `TestDeactivatedAccountSessionIsRefused` in [security_test.go][sectest]). All users: replace `SESSION_SECRET`, as documented in [policies.md, Session lifetime][policies-session]. |
| V7.5.1 | Changing anything that affects authentication needs full re-authentication | Pass | Password change, account deletion, and now linking and unlinking Google need the current password or a fresh Google sign-in. Password change and deletion: `TestSensitiveActionsNeedTheCurrentPassword` in [asvs_l2_test.go][l2-test]. Unlink: the same test (wrong or missing password gives 422 `current_password_incorrect`, the Google id stays, the session stays), `TestGoogleUnlinkNeedsPassword` and `TestUnlinkGoogleNeedsPassword`. Link: the password is checked before the Google URL exists (`TestGoogleLinkNeedsPassword` in [google_test.go][google-h-test]), the OAuth state keeps a proof flag and never the password (`TestGoogleLinkStateKeepsProofNotPassword`), and a state without the proof cannot link (`TestGoogleLinkNeedsProof`). The check is the constant-time Argon2id one of a password change and shares its per-account limit `RL_ACCOUNT_PASSWORD` (`TestRateLimitsPerAccount`). Each check is logged as a `security event` line with the account id and the outcome, never the password. |
| V7.5.2 | Users can see their active sessions and end any of them | Pass | Fixed in [#348][pr348] (api) and [#346][pr346] (page): the session registry lists each signed-in device, and `DELETE /account/sessions/{id}` or `/others` ends one or all others at once, with an audit row. Only the caller's own sessions are found. `TestEndOneSession`, `TestEndOthersKeepsThisDevice` in [registry_test.go][registry-test]; `TestSessionsListAndEnd`, `TestSessionsEndOthers` (contract, CSRF, other account 404, audit) in [sessions_integration_test.go][sessions-int]. The page: `SessionsPage` in [sessions-page.test.tsx][sessions-page-test] (list, sign out one after a confirmation, sign out all others, focus after a sign-out), [sessions.spec.ts (mock)][sessions-mock-spec] (list, sign out one and all, axe in light and dark) and [sessions.spec.ts (compose)][sessions-spec] (one browser signs the other out). |
| V7.6.1 | RP and IdP session lifetimes and termination behave as documented | Pass | Documented in [policies.md, Session lifetime][policies-session]; account deletion needs a Google sign-in from the last 5 minutes (`TestGoogleReauthSetsAccountKey` in [google_test.go][google-h-test]). |
| V7.6.2 | A session is created only with the user's consent or action | Pass | A Google sign-in starts only from a button (`POST /auth/google/start`), and the callback needs the single-use `state` bound to this browser (`TestGoogleCallbackRejects`, `TestGoogleStateReplayedOrExpired` in [google_test.go][google-h-test]). Password and code sign-ins are explicit form posts. |

## V8 Authorization

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V8.1.2 | Documentation defines field-level read and write rules | Pass | Each contract operation names the fields it accepts and the fields the server owns (`readOnly`) ([openapi.yaml][openapi]); [architecture decisions][decisions-authz] and BR-21 say what admins see. `TestMassAssignmentChangesNothingElse` in [asvs_l2_test.go][l2-test] checks it. |
| V8.2.3 | Field-level access is limited to callers allowed those fields (no BOPLA) | Pass | Role, status, e-mail and owner cannot be written through user routes (`TestMassAssignmentChangesNothingElse`); responses never carry the password hash and admins see counts only (L1 V15.3.1). |
| V8.4.1 | Multi-tenant apps keep tenants apart | N/A | Not multi-tenant. Isolation between users is L1 V8.2.2. |

## V9 Self-contained Tokens

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V9.2.2 | A token is checked to be the right type for its purpose | Pass | Session tokens must carry the fixed HS256 header and this api's MAC (`TestTokenValidation` in [session_test.go][session-test]); Google ID tokens are used only to sign in and are never accepted as a session ([oidc.go][oidc]). The Google `state` and pending tokens are random keys in Valkey, not JWTs. |
| V9.2.3 | A service accepts only tokens meant for it (audience) | Pass | Google ID tokens must have `aud` equal to our client id (`TestVerifyRejects` in [oidc_test.go][oidc-test]). Session tokens are signed with a key only this api holds, so no other service issues or accepts them. |
| V9.2.4 | An issuer using one key for several audiences restricts each token's audience | N/A | The app issues tokens for one audience only: itself. |

## V10 OAuth and OIDC

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V10.1.1 | Tokens go only to components that need them | Pass | The api exchanges the Google code and keeps the tokens server-side; the browser gets only our session cookie (the contract's `GoogleStartResponse` holds just the authorization URL, [auth.yaml][auth-yaml]). |
| V10.1.2 | The client accepts AS values only from a flow this browser started (PKCE, state, nonce) | Pass | A random `state`, `nonce` and PKCE verifier per flow (130 bits each, `rand.Text`), with `state` bound to this browser by a cookie (`TestAuthURLCarriesPKCEStateAndNonce` in [oidc_test.go][oidc-test]; `TestGoogleCallbackRejects`, `TestGoogleStateReplayedOrExpired` in [google_test.go][google-h-test]). |
| V10.2.1 | The code flow is protected from CSRF with PKCE or `state` | Pass | Both: PKCE S256 and a single-use `state` (same tests). |
| V10.2.2 | A client of several AS defends against mix-up | N/A | One authorization server (Google). |
| V10.3.1 | A resource server checks the access-token audience | N/A | The api accepts no OAuth access tokens; it is not a resource server. |
| V10.3.2 | A resource server decides from the delegated-authorisation claims | N/A | Not a resource server. |
| V10.3.3 | A resource server identifies users by non-reassignable claims | N/A | Not a resource server. |
| V10.3.4 | A resource server checks the required authentication strength | N/A | Not a resource server. |
| V10.4.6 | The AS requires PKCE for the code grant | N/A | Not an authorization server. The app as a client always sends PKCE S256. |
| V10.4.7 | Dynamic client registration is guarded | N/A | Not an authorization server. |
| V10.4.8 | Refresh tokens have an absolute expiry | N/A | Not an authorization server; the app keeps no refresh tokens. |
| V10.4.9 | Users can revoke refresh and reference tokens | N/A | Not an authorization server. |
| V10.4.10 | Confidential clients authenticate on back-channel requests | N/A | Not an authorization server. As a client, the api sends its client secret on the token request. |
| V10.4.11 | The AS gives a client only the scopes it needs | N/A | Not an authorization server. The app asks only for `openid email`. |
| V10.5.1 | ID token replay is prevented (nonce) | Pass | The `nonce` claim must equal the one sent ("wrong nonce" and "empty nonce" in `TestVerifyRejects`, [oidc_test.go][oidc-test]). |
| V10.5.2 | The user is identified by `sub`, which cannot be reassigned | Pass | Google accounts are stored and found by `sub`, which Google never reassigns ([google_store.go][google-store]; `TestGoogleLinkFlow` in [google_test.go][google-h-test]). |
| V10.5.3 | AS metadata with an issuer other than the configured one is rejected | Pass | `TestDiscoveryIssuerMismatch` in [oidc_test.go][oidc-test]. |
| V10.5.4 | The ID token `aud` equals the client id | Pass | `TestVerifyRejects` in [oidc_test.go][oidc-test]. |
| V10.5.5 | Back-channel logout tokens are checked | N/A | No back-channel logout. |
| V10.6.1 | The OP allows only safe response modes | N/A | Not an OpenID Provider. |
| V10.6.2 | The OP guards against forced logout | N/A | Not an OpenID Provider. |
| V10.7.1 | The AS gets consent for each authorization | N/A | Not an authorization server. |
| V10.7.2 | The consent prompt is clear | N/A | Not an authorization server. |
| V10.7.3 | Users can review and revoke consents | N/A | Not an authorization server. |

## V11 Cryptography

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V11.1.1 | A key management policy and lifecycle are documented | Pass | [policies.md, Keys and cryptography][policies-crypto] (added in this change). |
| V11.1.2 | A cryptographic inventory lists keys, algorithms and certificates and where each may be used | Pass | [policies.md, Keys and cryptography][policies-crypto], Inventory. |
| V11.2.1 | Industry-validated crypto implementations are used | Pass (review) | Go standard library (`crypto/hmac`, `crypto/sha256`, `crypto/rsa`, `crypto/rand`, `crypto/tls`), `golang.org/x/crypto/argon2`, Web Crypto in the browser, and Caddy for TLS; no home-made primitives. A test cannot prove where a library came from. |
| V11.2.2 | Crypto is agile: algorithms, parameters and keys can be changed | Pass (review) | Argon2id parameters are read from each stored hash, so they can be raised without a migration ([register_crypto.go][crypto]); every key comes from the environment. Changing the session algorithm is a code change that signs everyone out. Reviewed, not testable as such. |
| V11.2.3 | Every primitive gives at least 128 bits of security | Pass (review) | HMAC-SHA256 with a key of at least 256 bits (`TestShortSecretRejected`), Argon2id with 256-bit output, 128-bit random ids and tokens, TLS by Caddy. Google signs ID tokens with 2048-bit RSA keys (about 112 bits); that is Google's choice, and the app only verifies them. |
| V11.3.3 | Encrypted data is protected against modification | N/A | The app encrypts no data itself (L1 V11.3.1). |
| V11.4.2 | Passwords use an approved, slow KDF with current parameters | Pass | Argon2id, 19 MiB, 2 passes, 1 lane: the OWASP minimum profile ([register_crypto.go][crypto]; `TestPasswordHashing` in [register_test.go][register-test]). |
| V11.4.3 | Hashes for signatures and integrity are collision-resistant, at least 256 bits | Pass | HMAC-SHA256 for sessions and SHA-256 elsewhere; `gosec` fails on MD5 and SHA-1 in [ci.yml][ci]. |
| V11.4.4 | Keys derived from passwords use an approved KDF with stretching | N/A | No key is derived from a password. |
| V11.5.1 | Non-guessable values come from a CSPRNG with at least 128 bits | Pass | Session token id 128 bits ([session.go][session]), CSRF token 128 bits ([csrf.go][csrf]), CSP nonce 128 bits ([csp.ts][csp]), Google `state`, `nonce` and verifier 130 bits or more, salts 128 bits; all from `crypto/rand` or Web Crypto. By design shorter: the 6-digit codes (V6.5.4) and the request id, which is not a secret. |
| V11.6.1 | Only approved algorithms for key generation and signatures | N/A | The app generates no key pairs and makes no public-key signatures; it only verifies Google's RS256. |

## V12 Secure Communication

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V12.1.2 | Only recommended cipher suites, strongest preferred | Pass (review) | Caddy's defaults (TLS 1.2 and 1.3, AEAD suites with forward secrecy only), not overridden in [Caddyfile.prod][caddy-prod]. No test checks the live handshake (as L1 V12.1.1). |
| V12.1.3 | mTLS client certificates are checked before use | N/A | No mTLS. |
| V12.3.1 | TLS for every connection in and out, including databases and monitoring | Pass | Browser, Google and SMTP traffic was already TLS. Every hop on `private-net` is TLS too: the api and worker to Postgres (`verify-full`; `pg_hba.conf` refuses TCP without TLS), Valkey (TLS port only), RustFS and Gotenberg (HTTPS only), Caddy to web and api, the web app to the api, `s3-init` to RustFS and the mirror job to RustFS. The db-to-backup WAL traffic was already pgBackRest TLS. What stays plain: the Postgres Unix socket (no network) and the worker's and backup's metrics, which now listen on loopback only, so no other container can reach them. Mailpit (dev and e2e only) has no TLS. [compose_test.sh][compose-test] checks the settings for each service, [caddyfile_test.sh][caddy-test] the upstreams, and `TestListenAndServeTLS` in [tls_test.go][tls-test] that the api refuses plain HTTP. Run on the stack on 29 Nov 2026: plain connections to Postgres, Valkey, RustFS, Gotenberg, the api and the web app are refused. |
| V12.3.2 | TLS clients validate server certificates | Pass (absence) | No client turns verification off, and SMTP STARTTLS checks the relay's name ([mailer.go][mailer]). Check: `grep -rn InsecureSkipVerify backend --include=*.go` finds nothing. |
| V12.3.3 | Internal HTTP services use TLS, with no plain fallback | Pass | The api (`TLS_CERT_FILE`), the web app ([server-tls.mjs][web-tls]), RustFS and Gotenberg serve HTTPS only, with no plain listener to fall back to. Every client URL is `https://` ([compose_test.sh][compose-test] fails on an `http://` URL to an internal service), and Caddy's upstreams are `https://` ([caddyfile_test.sh][caddy-test]). |
| V12.3.4 | Internal TLS uses trusted or pinned certificates | Pass | The `keys` service makes an internal CA with an X.509 name constraint: it can sign only the DNS names `db`, `valkey`, `rustfs`, `gotenberg`, `api` and `web`, and no IP address, email or URI name. Every client trusts only that CA for internal names and verifies the host name: Go through `SSL_CERT_DIR` and `PGSSLMODE=verify-full`, Node through `NODE_EXTRA_CA_CERTS`, Caddy through `tls_trust_pool`, curl and `valkey-cli` through `--cacert`. Nothing turns verification off. [keys_test.sh][keys-test] checks each certificate, the CA key staying in the master folder, and that a certificate the CA signs for another name (`accounts.google.com`) or for an IP, email or URI name fails verification. Certificates last 825 days and are renewed 30 days before they expire. |

## V13 Configuration

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V13.1.1 | All communication needs are documented, including external services | Pass | [policies.md, Communication][policies-comm] (added in this change) and [architecture decisions][decisions-network]. |
| V13.2.1 | Backend components authenticate to each other with individual accounts, not unchanging shared passwords | Pass | Every backend service now needs a sign-in, with an account of its own. Valkey has no anonymous user; the api and the worker sign in as `api` and `worker` ([valkey-start.sh][valkey-start]). Gotenberg's render routes need basic auth (`TestBasicAuth` in [pdf_test.go][pdf-test], [gotenberg-start.sh][gotenberg-start]). The api and worker use the RustFS user `cre-app`, the mirror job `cre-mirror`, and Postgres `cre_app`. The internal passwords are random, made by the `keys` service and changed with `keys rotate` ([deploy runbook, Secrets][deploy-secrets]). [keys_test.sh][keys-test] and [compose_test.sh][compose-test] check them. The SMTP relay and Google use the provider's credentials. Run on the stack on 29 Nov 2026: anonymous `PING` answers `NOAUTH`, and Gotenberg answers 401 without the password. |
| V13.2.2 | Backend connections use least-privilege accounts | Pass | Postgres: the api and worker use `cre_app`, which cannot change `audit_log` (`approle_test.go`, [deploy runbook][deploy-roles]). Valkey: neither user may run admin or dangerous commands (`CONFIG`, `FLUSHALL`, `KEYS`, `DEBUG`...), and `worker` may touch only the job queue keys (`asynq:*`), not sessions or codes ([valkey-start.sh][valkey-start], [keys_test.sh][keys-test]). RustFS: `cre-app` may only read, write and delete objects under `reports/` and `exports/` and list the app bucket; it cannot make buckets or use the admin API. `s3-init` checks this at every start ([s3-init.sh][s3-init]). The root key reaches only rustfs and `s3-init` ([compose_test.sh][compose-test]). The api's Valkey user still covers every key outside the queue, because it owns all of them. |
| V13.2.3 | Service credentials are not defaults | Pass | `deploy/init-env.sh` makes every secret at random and refuses an env file with a missing or placeholder secret ([init_env_test.sh][init-env-test]); `compose.yaml` stops when `APP_DB_PASSWORD` is unset. |
| V13.2.4 | An allow list defines the external systems the app may reach | Pass | Only the api (and the optional backup) are on `egress-net`; every other service is on the internal-only `private-net` ([architecture decisions][decisions-network]). [compose_test.sh][compose-test] renders the stacks and fails if another service reaches `egress-net`, if `private-net` is not internal, or if anything but Caddy publishes a port. The api reaches only the hosts in its config. |
| V13.2.5 | The server is configured with an allow list of where it may send requests or load files | Pass | Same as V13.2.4: destinations come only from configuration, and the network rules checked by [compose_test.sh][compose-test] limit who can reach the internet. |
| V13.3.1 | A secrets manager (vault) creates, stores and rotates backend secrets | Pass (review) | A file-based store, not a vault server: on one host a vault would only move the same root-only secret to another place. **Create:** `init-env.sh` makes every secret in `.env.prod`, and the `keys` service makes the internal ones. **Store:** both are readable only by root, and neither is in git or in an image. **Control access:** compose gives each service only its own secrets, as files (mode 0400, owned by the service's user), never as environment variables, so `docker inspect` shows none ([compose_test.sh][compose-test]). **Rotate and destroy:** the steps are in the [deploy runbook][deploy-secrets] and in [incident.md][incident-rotate]. What it does not give: encryption beyond the host disk, an audit trail of who read a secret, or one store for several hosts. A vault (or an HSM at Level 3) is the next step if the app moves to more than one host. |
| V13.3.2 | Access to secrets follows least privilege | Pass | Each container gets only its own secret files ([compose.yaml][compose]): the worker has no session, SMTP or Google secrets, only `migrate` gets the owner database URL, only rustfs and `s3-init` get the RustFS root key, and each service mounts only its own folder of the `keys` volume. [compose_test.sh][compose-test] checks the list for each service in the dev, e2e and production stacks. |
| V13.4.2 | Debug modes are off in production | Pass (absence) | `APP_ENV` defaults to `production`, the web image is a production Next.js build, and the `(dev)` pages answer 404 in production ([(dev)/layout.tsx][dev-layout]). Check: `grep -rn "net/http/pprof" backend --include=*.go` finds nothing. |
| V13.4.3 | No directory listings | Pass | Caddy has no `file_server`; `caddyfile_test.sh` checks it ([caddyfile_test.sh][caddy-test], added in [#322][pr322]). |
| V13.4.4 | HTTP TRACE is not supported in production | Pass | Caddy answers `TRACE` and `TRACK` with 405. Before, they reached the apps: fixed in [#322][pr322] (checked in [caddyfile_test.sh][caddy-test]). |
| V13.4.5 | Internal docs and monitoring endpoints are not exposed | Pass | `/metrics` and `/readyz` sit outside `/api/v1` and Caddy does not route them (`caddyfile_test.sh` checks no route names them, [#322][pr322]); the api serves no OpenAPI document. |

## V14 Data Protection

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V14.1.1 | Sensitive data is identified and classified into protection levels | Pass | [policies.md, Data classification][policies-data] (added in this change). |
| V14.1.2 | Each protection level has documented requirements | Pass | [policies.md, Data classification][policies-data] and [Log inventory][policies-logs]. |
| V14.2.2 | Sensitive data is not cached in server components | Pass | Caddy has no cache; Valkey holds only the session record (role, status, version), rate counters, code hashes and Google flow state, each with a short TTL. Api answers are `no-store` unless the api says otherwise ([#322][pr322]). |
| V14.2.3 | Sensitive data is not sent to untrusted parties such as trackers | Pass | No analytics or third-party scripts; the page policy allows scripts and connections to this origin only ("allows no Google script or frame" in [csp.test.ts][csp-test]). |
| V14.2.4 | Controls for each protection level are implemented as documented | Pass | The export is pseudonymised (`TestResearchExportHidesIdentityAndHonoursScope` in [export_integration_test.go][export-test]); logs carry no secrets or e-mail (`TestLogsCarryNoSecretsOrPersonalData`); deletion removes the e-mail and Google id (`TestDeleteWithPassword` in [handler_integration_test.go][account-test]). |
| V14.3.2 | Sensitive responses carry `Cache-Control: no-store` | Pass | Caddy adds `no-store` to every api answer that has no Cache-Control of its own; the catalogue keeps `private, no-cache`. Before, only some handlers set it: fixed in [#322][pr322] (`caddyfile_test.sh`, "api answers are not cached" in [security-headers.spec.ts][headers-spec]). Pages already send `no-store` or `private`. |
| V14.3.3 | Browser storage holds no sensitive data except session tokens | Pass | Only the theme choice ([theme.ts][theme]) and which answer groups are collapsed ([collapse.ts][collapse]). The session is an `HttpOnly` cookie, and log out clears tab storage (`clearClientData` in [logout.test.ts][web-logout-test]). |

## V15 Secure Coding and Architecture

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V15.1.2 | An inventory (SBOM) of third-party components is kept, from trusted repositories | Pass | Every release run builds a CycloneDX SBOM of the Go modules and the pnpm lockfile, fails if either part is empty, and attaches it to each GitHub release ([release.yml][release]; added in [#323][pr323]). Go modules come through `proxy.golang.org` with `go.sum` checks, npm packages from the npm registry with lockfile integrity hashes. |
| V15.1.3 | Costly functions are documented with how availability is protected | Pass | [policies.md, Costly functions][policies-costly] (added in this change). |
| V15.2.2 | Defences against loss of availability from costly functions are in place | Pass | Reports and exports run on the worker queues with timeouts (`TestLoadWorkerJobLimits` in [config_test.go][config-test]); requests time out (`TestTimeoutReturns504`); report requests are rate limited (`TestRateLimitOnReportRequests`). |
| V15.2.3 | Production has no test code, samples or development features | Pass (review) | Images hold only the built binaries or the Next.js standalone output ([backend Dockerfile][backend-dockerfile], [web Dockerfile][web-dockerfile]); the `(dev)` pages answer 404 in production; MSW mocks run only with `NEXT_PUBLIC_API_MOCKS=1`. No test inspects the images (as L1 V13.4.1). |
| V15.3.2 | Backend calls to external URLs do not follow redirects unless intended | Pass | The Google and Gotenberg clients now refuse redirects; the S3 client (minio-go) already did. Fixed in [#319][pr319] (`TestDiscoveryDoesNotFollowRedirects` in [oidc_test.go][oidc-test], `TestRenderDoesNotFollowRedirects` in [pdf_test.go][pdf-test]). |
| V15.3.3 | Mass assignment is prevented: each action accepts only its own fields | Pass | Handlers decode into per-operation types; auth routes refuse unknown fields. `TestMassAssignmentChangesNothingElse` in [asvs_l2_test.go][l2-test] sends role, status, e-mail and owner fields and checks nothing changes. |
| V15.3.4 | The client IP comes from trusted proxy fields and is used for logs and rate limits | Pass | `TestRealIPIgnoresHeaderFromUntrustedPeer` in [router_test.go][router-test]; the rate limiter and the request log both use `ClientIP`. |
| V15.3.5 | Types are checked and comparisons are strict (no type juggling) | Pass | Go is statically typed and the web app is TypeScript in strict mode; `pnpm --dir web typecheck` runs in [ci.yml][ci]. |
| V15.3.6 | JavaScript avoids prototype pollution | Pass (review) | No code merges untrusted JSON into objects by dynamic keys; API data is typed by the generated client and read field by field. Reviewed; there is no lint rule for it. |
| V15.3.7 | HTTP parameter pollution is prevented | Pass (review) | Each value has one source: path values from chi, query values bound by the generated code, the body by `encoding/json`, and the session from its cookie; no handler merges sources. Reviewed. |

## V16 Security Logging and Error Handling

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V16.1.1 | A log inventory says what is logged at each layer, the format, where, who can read it and how long it is kept | Pass | [policies.md, Log inventory][policies-logs] (added in this change). |
| V16.2.1 | Each log entry has when, where, who and what | Pass | The request line has time, request id, client IP, method, path, status and duration, and now the account id. Before, it had no "who": fixed in [#324][pr324] (`TestLoggerNamesTheAccount` in [base_test.go][base-test]). |
| V16.2.2 | Log times are synchronised and in UTC or with an offset | Pass | `log/slog` writes RFC 3339 times with the zone offset (`TestLoggerNamesTheAccount` checks the time field). Containers take the host clock, which the [deploy runbook][deploy-clock] keeps on NTP and checks at deploy. |
| V16.2.3 | Logs go only to the documented destinations | Pass (review) | The api and worker write only to stdout (`log.New(os.Stdout, …)` in `cmd/api` and `cmd/worker`), as the [log inventory][policies-logs] says. Reviewed. |
| V16.2.4 | Logs use a common format the log processor can read | Pass | JSON lines (`TestRequestIDInRecord` in [log_test.go][log-test]). |
| V16.2.5 | Sensitive data is logged only as its protection level allows | Pass | `TestLogsCarryNoSecretsOrPersonalData` in [asvs_l2_test.go][l2-test] runs a full sign-up, sign-in, change, reset and log out at debug level and finds no e-mail, password, code, session or CSRF token in the logs. |
| V16.3.1 | All authentication operations are logged, success and failure | Pass | Every sign-in, sign-up, code and reset request has a request line with its path (the method) and status (the outcome); `TestLogsCarryNoSecretsOrPersonalData` checks the 401, 200 and 422 lines are there. Refused password sign-ins are also counted by reason in `auth_login_failures_total` (`TestLoginFailuresCounted` in [login_test.go][login-test]). |
| V16.3.2 | Failed authorisation attempts are logged | Pass | A refused request (401, 403, 404) has its request line with the account id when signed in ([base.go][base]; `TestLoggerNamesTheAccount`). |
| V16.3.3 | Documented security events and attempts to bypass controls are logged | Pass | CSRF refusals (403), rate-limit hits (429) and validation failures (422) are on the request line, and rate-limit hits are counted per limiter in `http_rate_limited_total` (`TestRateLimitHitsCounted` in [ratelimit_test.go][ratelimit-test]); admin actions are in the audit log ([policies.md, Log inventory][policies-logs]). What to do with them is in the [incident runbook][incident]. |
| V16.3.4 | Unexpected errors and security control failures are logged | Pass | Panics are logged with the stack (`TestRecovererReturnsEnvelope` in [base_test.go][base-test]); handlers log the cause of every 500; a session check that cannot reach Valkey is logged and refused ([session.go][mw-session]); a failed SMTP STARTTLS is logged by the sender. |
| V16.4.1 | Log data is encoded to prevent log injection | Pass (review) | Every log line is JSON from `log/slog`, which escapes control characters, and the request id is made by the server, never taken from the client ([base.go][base]). Reviewed. |
| V16.4.2 | Logs are protected from unauthorised access and change | Pass (review) | Container logs are root-only on the host and the apps cannot read them back. The audit log is append-only for the app role (`audit_log` grants in the [deploy runbook][deploy-roles]). In production the logs are in the host journal, readable by root and the groups journald gives access to (`systemd-journal`, and `adm` or `wheel` by distribution), kept for a set time ([deploy runbook][deploy-logs]). Reviewed. |
| V16.4.3 | Logs are sent to a logically separate system | Fail | Not met until a log host exists. What is in place: production containers log to the host journal, which keeps them after a container is recreated ([compose_test.sh][compose-test] checks every production service), and [setup.sh][logs-setup] `forward` sends the app's lines to a separate log host with syslog over TLS: the host's certificate and name are checked, and a disk queue holds lines while it is down ([logs_test.sh][logs-test]). The receiving side is [receiver.conf.example][logs-receiver]. It stays off because it needs a second machine or a log service, and someone to choose retention and access. Once forwarding runs in production, this row is Pass. Comment on IO-287. |
| V16.5.1 | Unexpected errors return a generic message with no internals | Pass | `TestRecovererReturnsEnvelope` and `TestWriteErrorShape` in [base_test.go][base-test]. |
| V16.5.2 | The app stays secure when an external resource fails | Pass | Rate limits fail open but sessions fail closed when Valkey is down (`TestRateLimitEmptyKeySkipsAndStoreErrorFailsOpen`; `TestRevocationCheckFailsClosed` in [session_test.go][session-test]); Gotenberg 5xx is retried once (`TestRenderRetriesOnceOn5xx`); no SMTP answers 503 `mail_unavailable`. |
| V16.5.3 | Failures fail securely, never open | Pass | `TestRevocationCheckFailsClosed`; a session check error answers 500, never lets the request through ([session.go][mw-session]); invalid input writes nothing (`TestUpsertRejectsInvalidAndUnknownWithoutWriting`). |

## V17 WebRTC

| ID | Requirement (paraphrase) | Status | Evidence |
| --- | --- | --- | --- |
| V17.1.1 | TURN relays only to non-reserved addresses | N/A | No WebRTC. |
| V17.2.1 | The DTLS certificate key is managed by policy | N/A | No WebRTC. |
| V17.2.2 | The media server uses approved DTLS suites and SRTP profiles | N/A | No WebRTC. |
| V17.2.3 | SRTP authentication is checked | N/A | No WebRTC. |
| V17.2.4 | The media server survives malformed SRTP | N/A | No WebRTC. |
| V17.3.1 | Signalling is rate limited against floods | N/A | No WebRTC. |
| V17.3.2 | Signalling survives malformed messages | N/A | No WebRTC. |

## Gaps

* **Open fails:** the nine rows in [Open fails](#open-fails). Most are infra: TLS, authentication and least privilege between the containers, a secrets vault and off-host logs. They share one fix (an infra issue that changes `compose.yaml`).
* **Pass (review) without a test:** V1.1.1, V1.3.9, V4.2.1, V11.2.1, V11.2.2, V11.2.3, V12.1.2, V13.3.1, V15.2.3, V15.3.6, V15.3.7, V16.2.3, V16.4.1, V16.4.2. They are met by design or configuration, but nothing in CI would notice a regression.
* **Not covered by any scan:** request smuggling (V4.2.1), TLS settings (V12.1.2) and the production Caddyfile in front of the real stack. The ZAP baseline scan runs against the e2e stack, which uses the dev Caddyfile.
* **npm has no CI vulnerability gate** like `govulncheck` (unchanged from Level 1). The SBOM from [#323][pr323] could feed one.

### Proposal: ZAP active scan

Not added here, as IO-287 asks. Today the `zap` job in [ci-e2e.yml](../../.github/workflows/ci-e2e.yml) runs only passive scans ([`e2e/zap/scan.sh`](../../e2e/zap/scan.sh)): the baseline on the public pages, the api scan in safe mode, and a signed-in automation plan ([`signed-in.yaml`](../../e2e/zap/signed-in.yaml)). An active scan would also send attacks (injection, path traversal, header and smuggling probes), which would turn several Pass (review) rows into tested ones. Proposed set-up:

1. A separate job, `zap-active`, on a nightly schedule and by hand (`workflow_dispatch`), not on every PR: an active scan takes 20 to 60 minutes and fills the database with junk.
2. A copy of `signed-in.yaml` with an `activeScan` job added after the spider, so it reuses the sign-in as the e2e user and the OpenAPI contract that the plan already loads.
3. Exclude `POST /auth/logout`, `DELETE /account` and the admin user actions from the attack, so the session and the seed users survive, and run against a fresh e2e database each night.
4. Start with a rules file that fails only on high alerts, and read the first reports before making it stricter.
5. Keep the report as an artifact; open findings as issues by hand.

[report-tmpl-test]: ../../backend/templates/report/report_test.go
[l2-test]: ../../backend/internal/securitytest/asvs_l2_test.go
[projects-test]: ../../backend/internal/service/projects/projects_internal_test.go
[projects-int]: ../../backend/internal/service/projects/projects_integration_test.go
[projects-sql]: ../../backend/internal/dal/queries/projects.sql
[versions-int]: ../../backend/internal/service/versions/versions_integration_test.go
[mailer]: ../../backend/internal/adapter/mailer/mailer.go
[mailer-test]: ../../backend/internal/adapter/mailer/mailer_test.go
[answers-test]: ../../backend/internal/service/assessments/answers_test.go
[answers-int]: ../../backend/internal/service/assessments/answers_integration_test.go
[login-h]: ../../backend/internal/http/handler/auth/login.go
[openapi]: ../../contracts/openapi/openapi.yaml
[auth-yaml]: ../../contracts/openapi/paths/auth.yaml
[tx]: ../../backend/internal/dal/tx.go
[tx-test]: ../../backend/internal/dal/tx_test.go
[audit]: ../../backend/internal/service/audit/audit.go
[sectest]: ../../backend/internal/securitytest/security_test.go
[sectest-rl]: ../../backend/internal/securitytest/ratelimit_test.go
[sectest-cov]: ../../backend/internal/securitytest/coverage_test.go
[session]: ../../backend/internal/service/session/session.go
[session-test]: ../../backend/internal/service/session/session_test.go
[registry-test]: ../../backend/internal/service/session/registry_test.go
[sessions-page-test]: ../../web/src/features/sessions/sessions-page.test.tsx
[sessions-mock-spec]: ../../e2e/mock/sessions.spec.ts
[sessions-spec]: ../../e2e/tests/auth/sessions.spec.ts
[registry-safety-test]: ../../backend/internal/service/session/registry_safety_test.go
[sessions-int]: ../../backend/internal/http/handler/account/sessions_integration_test.go
[mw-session]: ../../backend/internal/http/middleware/session.go
[csrf]: ../../backend/internal/http/middleware/csrf.go
[csrf-test]: ../../backend/internal/http/middleware/csrf_test.go
[base]: ../../backend/internal/http/middleware/base.go
[base-test]: ../../backend/internal/http/middleware/base_test.go
[router-test]: ../../backend/internal/http/router_test.go
[log-test]: ../../backend/internal/platform/log/log_test.go
[google-h]: ../../backend/internal/http/handler/auth/google.go
[google-h-test]: ../../backend/internal/http/handler/auth/google_test.go
[google-store]: ../../backend/internal/service/auth/google_store.go
[oidc]: ../../backend/internal/adapter/oidc/oidc.go
[oidc-test]: ../../backend/internal/adapter/oidc/oidc_test.go
[pdf-test]: ../../backend/internal/adapter/pdf/pdf_test.go
[reports-svc]: ../../backend/internal/service/reports/reports.go
[reports-h-test]: ../../backend/internal/http/handler/reports/reports_test.go
[register-test]: ../../backend/internal/service/auth/register_test.go
[reset-test]: ../../backend/internal/service/auth/reset_test.go
[crypto]: ../../backend/internal/service/auth/register_crypto.go
[common]: ../../backend/internal/service/auth/common_passwords.go
[common-test]: ../../backend/internal/service/auth/common_passwords_test.go
[account-test]: ../../backend/internal/http/handler/account/handler_integration_test.go
[admin-users-test]: ../../backend/internal/http/handler/admin/users_integration_test.go
[export-test]: ../../backend/internal/worker/export/export_integration_test.go
[config-test]: ../../backend/internal/config/config_test.go
[csp]: ../../web/src/lib/security/csp.ts
[csp-test]: ../../web/src/lib/security/csp.test.ts
[appshell]: ../../web/src/features/shell/AppShell.tsx
[theme]: ../../web/src/lib/theme/theme.ts
[collapse]: ../../web/src/features/assessment/collapse.ts
[web-logout-test]: ../../web/src/features/shell/logout.test.ts
[dev-layout]: ../../web/src/app/(dev)/layout.tsx
[headers-spec]: ../../e2e/tests/meta/security-headers.spec.ts
[login-spec]: ../../e2e/tests/auth/login.spec.ts
[caddy-prod]: ../../deploy/compose/Caddyfile.prod
[caddy-test]: ../../deploy/test/caddyfile_test.sh
[compose]: ../../deploy/compose/compose.yaml
[compose-test]: ../../deploy/test/compose_test.sh
[keys-test]: ../../deploy/test/keys_test.sh
[logs-test]: ../../deploy/test/logs_test.sh
[logs-setup]: ../../deploy/logs/setup.sh
[logs-receiver]: ../../deploy/logs/receiver.conf.example
[deploy-logs]: ../runbooks/deploy-reference.md#logs
[tls-test]: ../../backend/internal/platform/httpserver/tls_test.go
[web-tls]: ../../web/server-tls.mjs
[valkey-start]: ../../deploy/compose/init/valkey-start.sh
[gotenberg-start]: ../../deploy/compose/init/gotenberg-start.sh
[s3-init]: ../../deploy/compose/init/s3-init.sh
[deploy-secrets]: ../runbooks/deploy-reference.md#where-secrets-live
[incident-rotate]: ../runbooks/incident.md#4-rotate-secrets
[deploy-clock]: ../runbooks/deploy-reference.md#clock
[incident]: ../runbooks/incident.md
[login-test]: ../../backend/internal/service/auth/login_test.go
[ratelimit-test]: ../../backend/internal/http/middleware/ratelimit_test.go
[init-env-test]: ../../deploy/test/init_env_test.sh
[deploy-roles]: ../runbooks/deploy-reference.md#database-roles
[ci]: ../../.github/workflows/ci.yml
[release]: ../../.github/workflows/release.yml
[backend-dockerfile]: ../../backend/Dockerfile
[web-dockerfile]: ../../web/Dockerfile
[decisions-authz]: ../specs/architecture/cre-architecture-decisions.md#authorisation-and-deletion
[decisions-network]: ../specs/architecture/cre-architecture-decisions.md#networking--routing
[policies-ctx]: policies.md#context-specific-words
[policies-signin]: policies.md#ways-to-sign-in
[policies-session]: policies.md#session-lifetime
[policies-limits]: policies.md#business-limits
[policies-costly]: policies.md#costly-functions
[policies-data]: policies.md#data-classification
[policies-crypto]: policies.md#keys-and-cryptography
[policies-logs]: policies.md#log-inventory
[policies-comm]: policies.md#communication
[pr312]: https://github.com/suppakorn-tae/cre-website/pull/312
[pr313]: https://github.com/suppakorn-tae/cre-website/pull/313
[pr315]: https://github.com/suppakorn-tae/cre-website/pull/315
[pr318]: https://github.com/suppakorn-tae/cre-website/pull/318
[pr319]: https://github.com/suppakorn-tae/cre-website/pull/319
[pr322]: https://github.com/suppakorn-tae/cre-website/pull/322
[pr323]: https://github.com/suppakorn-tae/cre-website/pull/323
[pr341]: https://github.com/suppakorn-tae/cre-website/pull/341
[pr347]: https://github.com/suppakorn-tae/cre-website/pull/347
[pr345]: https://github.com/suppakorn-tae/cre-website/pull/345
[pr324]: https://github.com/suppakorn-tae/cre-website/pull/324
[pr327]: https://github.com/suppakorn-tae/cre-website/pull/327
[pr346]: https://github.com/suppakorn-tae/cre-website/pull/346
[pr348]: https://github.com/suppakorn-tae/cre-website/pull/348
