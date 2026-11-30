# ISO/IEC 27001:2022 Annex A mapping

**Standard:** ISO/IEC 27001:2022, Annex A: 93 controls in four themes (5 organisational, 6 people, 7 physical, 8 technological). IDs and names are as published (2022 numbering). Read ISO/IEC 27002:2022 for the full control text.

**This is a mapping, not a certification.** ISO/IEC 27001 certifies an organisation's information security management system (scope, risk assessment, Statement of Applicability, internal audit, management review). This page shows which Annex A controls the product, its code and its delivery pipeline already meet, with proof in the repo, and where the gaps are. It is not a Statement of Applicability and no auditor has reviewed it.

**Scope:** the api, worker and migrate binaries (`backend/`), the web app (`web/`), the OpenAPI contract, the compose stacks and deploy scripts (`deploy/`), CI and release (`.github/`), and the runbooks. Checked on 29 Nov 2026 against `main` plus the fixes listed below.

Related: [ASVS Level 1 checklist](asvs-l1.md), [OWASP Top 10 mapping](owasp-top-10.md), [policies](policies.md).

## Summary

| Status | Controls |
| --- | ---: |
| Met | 39 |
| Partly met | 11 |
| Not met | 1 |
| **Mapped to the software** | **51** |
| Organisational (not covered by this repo) | 42 |
| **Total** | **93** |

* **Met:** the software or the pipeline does what the control asks, and the proof column links the test, CI job, config or runbook that shows it. Where part of a control is a people or management task, the row says so; the status covers the part the repo can hold.
* **Partly met:** some of it is in place; the rest is under [Open gaps](#open-gaps).
* **Not met:** nothing in the repo meets it yet; see [Open gaps](#open-gaps).
* **Organisational:** a people, physical, supplier or management control. Listed under [Organisational controls](#organisational-not-covered-by-this-repo).

Test names in backticks are Go, Vitest or Playwright tests in the linked file. Integration tests (`_integration_test.go` and the `securitytest` package) need Docker and run in the required `backend` CI job.

### Fixed for this mapping

| Control | What was wrong | Fix |
| --- | --- | --- |
| 8.20, 8.22 | Network segregation lived in the compose files with no test | [`compose_test.sh`][compose-test] in the `deploy` CI job ([#309](https://github.com/suppakorn-tae/cre-website/pull/309)) |
| 8.32 | CONTRIBUTING listed three required checks; `main` requires five | [Required checks][contrib-checks] corrected ([#310](https://github.com/suppakorn-tae/cre-website/pull/310)) |
| 8.17 | The runbook never asked for clock sync | [Clock][deploy-clock] step in the deploy runbook ([#311](https://github.com/suppakorn-tae/cre-website/pull/311)) |
| 8.16 | Failed sign-ins and rate-limit hits were not in the metrics | `auth_login_failures_total` and `http_rate_limited_total` ([#314](https://github.com/suppakorn-tae/cre-website/pull/314)) |
| 5.24–5.28 | No written incident procedure | [Incident runbook][incident] ([#316](https://github.com/suppakorn-tae/cre-website/pull/316)) |
| 5.21 | Most GitHub Actions ran by a moving major tag | Every action pinned to a commit SHA ([#317](https://github.com/suppakorn-tae/cre-website/pull/317)) |
| 6.8 | No way to report a vulnerability (G6) | A repository admin turned on GitHub private vulnerability reporting; [`SECURITY.md`][security-md] says how to report and what happens next |
| 8.29 | `zap` was not a required check (G10) | A repository admin made `zap` a required check on `main` |
| 8.4, 8.32 | Branch protection required no approving review (G11) | A repository admin made `main` require one approving review |

## 5 Organisational controls

| ID and name | How we meet it | Proof | Status |
| --- | --- | --- | --- |
| 5.3 Segregation of duties | An admin cannot change, deactivate or delete their own account, and the last active admin cannot be demoted. Admins manage users and settings but cannot read anyone's projects. In the pipeline, the author never merges: a reviewer that did not write the code does, and hotspot paths need a human. | `TestAdminCannotActOnOwnAccount` in [users_integration_test.go][admin-users-h-test]; `TestLastActiveAdminCannotBeChanged` in [users_integration_test.go][admin-users-s-test]; [merge rules][contrib-merge] | Met |
| 5.8 Information security in project management | Every issue names its spec references and owned paths; security has its own milestone; the agent rules forbid admin reads of user data and English-only or spec-code text, and the definition of done needs tests and green CI. | [AGENTS.md][agents]; [NFR-02, NFR-03][requirements] | Met |
| 5.9 Inventory of information and other associated assets | Every data store and what it holds is listed (Postgres, Valkey, RustFS, volumes, backups), and every table in the schema. Dependencies are pinned in lockfiles; images are pinned by digest. A software bill of materials is part 1 of the same issue (ASVS Level 2). | [Data placement][ad-data]; [Database][ad-db]; `pnpm-lock.yaml`, `backend/go.sum`; [deploy.sh][deploy-sh] | Met |
| 5.14 Information transfer | HTTPS only with HSTS; OTP mail only over STARTTLS in production; Google calls over HTTPS; off-site backups encrypted before upload. Reports and exports leave only through the api, after an ownership or admin check, and each export download is audited. | [Caddyfile.prod][caddy-prod]; [caddyfile_test.sh][caddy-test]; `TestSendRequireTLSFailsWithoutStartTLS` in [mailer_test.go][mailer-test]; `TestReportDownloadIsOwnerOnly` in [security_test.go][sectest]; `TestExportDownloadStreamsZip` in [export_test.go][admin-export-test] | Met |
| 5.15 Access control | Two roles (`user`, `admin`). The session middleware loads role and status from the database on every request; `/admin` needs the admin role; every user-data query carries the owner id; no admin bypass. A coverage test fails when a contract route has no security test. | [rbac.go][rbac]; [Authorisation and deletion][ad-authz]; `TestSessionRequired`, `TestAdminRoutesRefuseUsers`, `TestObjectLevelAuthorisation` in [security_test.go][sectest]; [coverage_test.go][sectest-cov] | Met |
| 5.16 Identity management | One account per verified e-mail (OTP) or Google identity; e-mail and Google id are unique; each account gets a random pseudonym. No shared or default accounts; the first admin is promoted by hand. Deactivate and delete (anonymise) end every session. | [Accounts, sign-in, sessions][ad-accounts]; `TestStartThenVerifyCreatesAccountOnlyAfterOTP` in [register_test.go][register-test]; `TestDeleteAnonymises` and `TestDeactivateEndsSessionAndReactivate` in [users_integration_test.go][admin-users-h-test] | Met |
| 5.17 Authentication information | Passwords hashed with Argon2id; OTPs stored as salted hashes, single use, 10-minute life. Production secrets are generated by `init-env.sh`, kept in a mode-600 file that git ignores, and checked before every deploy; the database role password is set at start and never written to a migration or an image. Secrets reach the containers only as files (mode 0400), each service gets only its own, and the internal service passwords (Valkey, Gotenberg, RustFS app user) are random per service and rotated with one command. | [register_crypto.go][crypto]; `TestPasswordHashing` in [register_test.go][register-test]; [Secrets][deploy-secrets]; [init_env_test.sh][init-env-test]; `TestSetAppPasswordErrorHidesPassword` in [approle_test.go][approle-test]; [compose_test.sh][compose-test]; [keys_test.sh][keys-test] | Met |
| 5.18 Access rights | Only an admin can change a role, and every change is audited with old and new values in the same transaction. A role change raises the session version, so it applies at once. Admin user list shows each role for review. A regular review of who is admin is a management task. | `TestChangeRole`, `TestActionRollsBackWithAudit` in [users_integration_test.go][admin-users-h-test]; `TestSessionBumpedOnDeactivateRoleAndDelete` in [users_integration_test.go][admin-users-s-test]; [Audit log][ad-audit] | Met |
| 5.21 Managing information security in the ICT supply chain | Lockfiles with frozen installs; `govulncheck` gates the backend; Dependabot security PRs for Go, npm and Actions; production images pinned by digest; every GitHub Action pinned to a commit SHA. | [ci.yml][ci]; [dependabot.yml][dependabot]; [policies: dependency remediation][policies-deps]; [deploy_test.sh][deploy-test] | Met |
| 5.24 Information security incident management planning and preparation | The incident runbook sets the technical steps: open a record, save evidence, contain, rotate, recover, learn. Who is on call and who decides is not set ([gap G1](#open-gaps)). | [incident.md][incident] | Partly met |
| 5.25 Assessment and decision on information security events | The runbook sorts events into cases with a response for each, and metrics show failed sign-ins and rate-limit hits. Who makes the call is organisational ([gap G1](#open-gaps)). | [incident.md: contain][incident-contain]; [metrics.go][metrics] | Partly met |
| 5.26 Response to information security incidents | Per-case containment (deactivate an account, end all sessions, rotate a secret, roll back, restore to a separate instance), each with a command and its effect. | [incident.md: contain][incident-contain]; [incident.md: rotate][incident-rotate]; [Roll back][deploy-rollback] | Met |
| 5.27 Learning from information security incidents | The runbook ends with a written cause and a change that stops it happening again (a test, a CI check, a policy or a runbook step). | [incident.md: close and learn][incident-learn] | Met |
| 5.28 Collection of evidence | The audit log is append-only for the app role; logs and audit rows share a request id; the runbook saves logs and the audit log before any redeploy. Production container logs are kept in the host journal for a set time, also after a container is recreated; shipping them to a separate log host is ready but off ([gap G2](#open-gaps)). | `TestAuditLogAppendOnlyForApplicationRole` in [accounts_jobs_audit_test.go][audit-grants-test]; `TestRequestLogCarriesRequestIDAndRealIP` in [router_test.go][router-test]; [incident.md: evidence][incident-evidence] | Partly met |
| 5.29 Information security during disruption | Security checks fail closed when a dependency is down (session check, revocation check); only the rate limiter fails open, on purpose. Backups and roll back exist. One host, no failover ([gap G4](#open-gaps)). | `TestRevocationCheckFailsClosed` in [session_test.go][session-test]; `TestValkeyOutageLogsCauseAndRequestIDAndAnswers500` in [session_test.go][mw-session-test]; [Data placement][ad-data] | Partly met |
| 5.30 ICT readiness for business continuity | RPO 5 min and RTO 4 h when backups are on; an automatic restore check; restore scenarios written down. No recorded drill yet ([gap G3](#open-gaps)). | [Backup and recovery][ad-backup]; [restore.md][restore]; [restore-check.sh][restore-check]; [preflight_test.sh][preflight-test] | Partly met |
| 5.33 Protection of records | The audit log cannot be changed or deleted by the app role and is kept indefinitely. Backups are encrypted, kept 5 weeks, and a monthly copy is kept 12 months under object lock. | [roles migration][roles-sql]; `TestAppRoleGrants` in [app_role_test.go][app-role-test]; `TestAuditHasNoWriteRoutes` in [audit_integration_test.go][audit-test]; [Backup and recovery][ad-backup] | Met |
| 5.34 Privacy and protection of PII | No personal names; organisation optional; retention notice at sign-up; account deletion anonymises; exports are pseudonymised, admin only and audited; admins see counts, not data. No legal review of the PDPA notice is in the repo ([gap G5](#open-gaps)). | [NFR-03][requirements]; `TestResearchExportHidesIdentityAndHonoursScope` in [export_integration_test.go][export-test]; `TestDeleteWithPassword` in [handler_integration_test.go][account-test]; [Deleted accounts][restore-deleted] | Partly met |
| 5.36 Compliance with policies, rules and standards for information security | Security rules are written as checklists with proof (ASVS, OWASP Top 10, this page), and CI enforces the parts that can be tested. | [asvs-l1.md](asvs-l1.md); [owasp-top-10.md](owasp-top-10.md); [ci.yml][ci]; [ci-e2e.yml][ci-e2e] | Met |
| 5.37 Documented operating procedures | Runbooks for local development, production deploy, roll back, backup and restore, and incidents, each step with a check. | [dev.md][dev]; [deploy.md][deploy]; [restore.md][restore]; [incident.md][incident] | Met |

## 6 People controls

| ID and name | How we meet it | Proof | Status |
| --- | --- | --- | --- |
| 6.8 Information security event reporting | Users can quote the request id from any error so the team can find it in the logs. Anyone can report a vulnerability privately through GitHub private vulnerability reporting (on since 29 Nov 2026); [`SECURITY.md`][security-md] explains how, the response times and the supported versions. | `TestNotFoundUsesEnvelopeWithRequestID` in [router_test.go][router-test]; [SECURITY.md][security-md]; `gh api repos/suppakorn-tae/cre-website/private-vulnerability-reporting` answers `{"enabled":true}` | Met |

## 8 Technological controls

| ID and name | How we meet it | Proof | Status |
| --- | --- | --- | --- |
| 8.2 Privileged access rights | Admin is a role in the database, never in the token; there is no admin sign-up; every admin action is audited. In the database, only `migrate` uses the owner role; the api and worker use `cre_app` and warn (or refuse, with `DB_REQUIRE_APP_ROLE=true` in production) when they connect with more rights. The same holds for the other stores: Valkey has no anonymous user and the worker's user reaches only the job queue; the api and worker use a RustFS user limited to the app bucket, and the RustFS root key reaches only rustfs and `s3-init`. | `TestRequireRole` in [session_test.go][mw-session-test]; [Database roles][deploy-db-roles]; [dbrole.go][dbrole]; `TestCheck` in [dbrole_test.go][dbrole-test]; `TestRequireAppRole` in [config_test.go][config-test]; [keys_test.sh][keys-test]; [compose_test.sh][compose-test] | Met |
| 8.3 Information access restriction | Every project, version, answer, result, report and job query is scoped to the session user; a foreign or soft-deleted id answers 404. Admins see project and version counts only. | `TestObjectLevelAuthorisation`, `TestListsOnlyShowOwnProjects`, `TestSoftDeletedProjectIs404`, `TestDashboardPanelsOnlyShowOwnProjects` in [security_test.go][sectest]; `TestListSearchAndCountsOnly` in [users_integration_test.go][admin-users-h-test] | Met |
| 8.4 Access to source code | `main` is protected: six required status checks and one approving review, enforced for everyone except the repository owner, the only admin (`gh api repos/suppakorn-tae/cre-website/branches/main --jq .protection`, admin only). Changes arrive only through PRs; CODEOWNERS names the owner. The human merge for hotspot paths is a rule in CONTRIBUTING, not a branch protection setting. | [Required checks][contrib-checks]; [merge rules][contrib-merge]; [CODEOWNERS][codeowners] | Met |
| 8.5 Secure authentication | Rate limits per IP and per e-mail, same answer and timing for every failure, server-checked sessions in httpOnly Secure cookies, CSRF checks, Google sign-in with PKCE, state and nonce. No second factor ([gap G7](#open-gaps)). | [policies: anti-automation][policies-rl]; [ratelimit_test.go][sectest-rl]; `TestLoginTimingSimilar` in [login_test.go][login-test]; `TestCSRFOnEveryMutation` in [security_test.go][sectest]; [oidc.go][oidc] | Partly met |
| 8.6 Capacity management | p95 under 1 s at 100 virtual users on 2 vCPU; CPU and memory limits per service in production; rate limits; per-user project and version limits; worker queues are separate so exports cannot starve reports. | [RESULTS.md][loadtest]; [compose.prod.yaml][compose-prod]; `TestLoadAPILimits` in [config_test.go][config-test] | Met |
| 8.8 Management of technical vulnerabilities | `govulncheck` fails the required `backend` job and runs nightly; `gosec` runs in golangci-lint; Dependabot security PRs; fix time frames by severity. npm has no CI gate and images are not scanned ([gap G8](#open-gaps)). | [ci.yml][ci]; [ci-e2e.yml][ci-e2e]; [.golangci.yml][golangci]; [policies: dependency remediation][policies-deps] | Partly met |
| 8.9 Configuration management | All settings from env. Example files list every key; `init-env.sh` generates secrets and `--check` rejects leftovers, weak values and loose file modes before every deploy; the api refuses to start in production without its secrets; images run by digest; the compose network layout is tested. | [env.prod.example][env-prod]; [.env.example][env-dev]; [init_env_test.sh][init-env-test]; [deploy_test.sh][deploy-test]; `TestLoadAPIRefusesProductionWithoutSessionSecret` in [config_test.go][config-test]; [compose_test.sh][compose-test] | Met |
| 8.10 Information deletion | Account deletion (by the user, with re-authentication, or by an admin) removes e-mail, password hash and Google id. Export files are deleted after 7 days; a replaced report's PDF is deleted. How long deleted data stays in backups is stated, and backups are never used to bring it back. | `TestDeleteWithPassword`, `TestDeleteWithGoogleReauth` in [handler_integration_test.go][account-test]; `TestSweepRemovesExpiredKeepsFresh` in [sweep_test.go][sweep-test]; `TestDownloadReplacedReportIsExpired` in [reports_integration_test.go][reports-test]; [Deleted accounts][restore-deleted] | Met |
| 8.11 Data masking | Research exports replace each account with its random pseudonym and drop e-mail and Google id. The audit list shows a null e-mail for an anonymised admin. | `TestResearchExportHidesIdentityAndHonoursScope` in [export_integration_test.go][export-test]; `TestAuditAnonymisedAdminHasNullEmail` in [audit_integration_test.go][audit-test] | Met |
| 8.12 Data leakage prevention | Request logs hold method, path, status, time and client IP only, never bodies or cookies; error bodies never carry stack traces; scripts never print secrets; the role password is hidden from errors. Downloads need ownership; images exclude `.git`. | `TestRequestLogCarriesRequestIDAndRealIP` in [router_test.go][router-test]; `TestRecovererReturnsEnvelope` in [base_test.go][base-test]; `TestSetAppPasswordErrorHidesPassword` in [approle_test.go][approle-test]; [.dockerignore][dockerignore] | Met |
| 8.13 Information backup | pgBackRest with WAL archiving, weekly full and daily differential, AES-256, off-site at another provider, monthly immutable copy; reports mirrored nightly; a preflight rejects a half-enabled setup; an automatic restore check. Backups are optional and no drill is recorded ([gap G3](#open-gaps)). | [Backup and recovery][ad-backup]; [restore.md][restore]; [restore-check.sh][restore-check]; [preflight_test.sh][preflight-test] | Partly met |
| 8.14 Redundancy of information processing facilities | Web, api and worker are stateless and can run as replicas, but production is one host with one Postgres primary and one Valkey ([gap G4](#open-gaps)). | [Scalability][ad-scale] | Not met |
| 8.15 Logging | JSON request logs with request id and the client IP from Caddy only; every admin action in the append-only audit log, in the same transaction, with old and new values. In production the logs go to the host journal with a set retention and survive a container being recreated; shipping them off the host is ready but off ([gap G2](#open-gaps)). | `TestRequestLogCarriesRequestIDAndRealIP`, `TestRealIPIgnoresHeaderFromUntrustedPeer` in [router_test.go][router-test]; [Audit log][ad-audit]; [audit_integration_test.go][audit-test] | Partly met |
| 8.16 Monitoring activities | `/metrics` exposes request counts and durations, failed OTP e-mails, refused sign-ins by reason and 429s by limiter; `/readyz` fails when a dependency is down; backup age metrics when backups are on. No alert rules or monitoring system ship with the repo ([gap G9](#open-gaps)). | [metrics.go][metrics]; `TestRegistryGathersSecurityCounters` in [metrics_test.go][metrics-test]; `TestReadyzFailsWhenCheckFails` in [router_test.go][router-test]; [metrics.sh][backup-metrics] | Partly met |
| 8.17 Clock synchronization | The database stores `timestamptz` in UTC; Google token checks allow 60 s of skew; the deploy runbook turns on NTP and the staging checklist checks it. | [Clock][deploy-clock]; [oidc.go][oidc] | Met |
| 8.18 Use of privileged utility programs | Containers run as non-root users; the database superuser is used only by `migrate` and by the runbooks' `psql` steps; the app role cannot touch the audit log. | [backend Dockerfile][dockerfile-backend]; [web Dockerfile][dockerfile-web]; [Database roles][deploy-db-roles]; `TestAppRoleGrants` in [app_role_test.go][app-role-test] | Met |
| 8.19 Installation of software on operational systems | Production never builds on the server: CI builds the images, and `deploy.sh` refuses `latest`, branches and short SHAs, resolves the tag to digests and records every deploy. | [release.yml][release]; [How a deploy flows][deploy-flow]; [deploy_test.sh][deploy-test] | Met |
| 8.20 Networks security | Only Caddy publishes ports (80, 443) and terminates TLS; everything else is on an internal network, where every hop is TLS too and each server refuses plain connections; Caddy sets the security headers and a deny-all CSP on the api; the api trusts forwarded IPs from Caddy only. | [compose_test.sh][compose-test]; [caddyfile_test.sh][caddy-test]; [security-headers.spec.ts][headers-spec]; `TestRealIPIgnoresHeaderFromUntrustedPeer` in [router_test.go][router-test] | Met |
| 8.21 Security of network services | TLS certificates from Let's Encrypt with HSTS; SMTP relay only with STARTTLS; Google OIDC over HTTPS with server-side token checks; off-site backup over TLS with certificate checks by default. Between containers, every server has a certificate from an internal CA that can sign only the service names, and every client checks it. | [Caddyfile.prod][caddy-prod]; `TestSendRequireTLSFailsWithoutStartTLS` in [mailer_test.go][mailer-test]; `TestVerifyRejects` in [oidc_test.go][oidc-test]; [restore.md variables][restore-vars]; [keys_test.sh][keys-test]; [caddyfile_test.sh][caddy-test] | Met |
| 8.22 Segregation of networks | Three networks: `public-net` (Caddy only), `private-net` (internal, every service) and `egress-net` (api, and backup when on). Worker, web and Gotenberg have no internet access. Tested for the dev stack and the production stack with backup on and off. | [Networking & routing][ad-net]; [compose_test.sh][compose-test] | Met |
| 8.24 Use of cryptography | Argon2id for passwords; HMAC-SHA256 session tokens with a 32-byte minimum secret and constant-time compare; `crypto/rand` OTPs; TLS on every connection, inside the private network too, with ECDSA P-256 certificates from a name-constrained internal CA; AES-256 backups. Key generation and rotation are in the runbooks. | [register_crypto.go][crypto]; `TestTokenValidation`, `TestShortSecretRejected` in [session_test.go][session-test]; [Secrets][deploy-secrets]; [incident.md: rotate][incident-rotate] | Met |
| 8.25 Secure development life cycle | One issue at a time with spec references; tests first; contract first; small commits; draft PR; required checks; review by someone who did not write the code; security checklists kept with proof. | [AGENTS.md][agents]; [CONTRIBUTING.md][contrib]; [ci.yml][ci] | Met |
| 8.26 Application security requirements | Security and privacy requirements are in the spec (NFR-02, NFR-03) and verified row by row against ASVS. | [requirements][requirements]; [asvs-l1.md](asvs-l1.md) | Met |
| 8.27 Secure system architecture and engineering principles | Layers point downward; authorisation in services and repositories; no admin bypass; results stored at submit and never recalculated on read; security checks fail closed; least-privilege database roles; segregated networks. | [architecture decisions][ad]; [owasp-top-10.md: A06](owasp-top-10.md#a062025-insecure-design) | Met |
| 8.28 Secure coding | sqlc-generated queries with parameters only; `html/template` and React escaping; no `eval`, no OS commands; typed handlers generated from the contract; `gosec`, golangci-lint, ESLint and TypeScript strict in CI. | [.golangci.yml][golangci]; [ci.yml][ci]; [owasp-top-10.md: A05](owasp-top-10.md#a052025-injection) | Met |
| 8.29 Security testing in development and acceptance | Security tests run the real router against Postgres and Valkey on every backend change; responses are checked against the contract; every e2e spec fails on a CSP violation; the ZAP baseline scan fails on medium or high alerts, and `zap` is a required check on `main`, so a failing scan blocks the merge. An active scan is proposed in [asvs-l2.md](asvs-l2.md#proposal-zap-active-scan) but not run. | [security_test.go][sectest]; [contract.go][contract]; [e2e/zap/scan.sh][zap]; [ci-e2e.yml][ci-e2e]; [Required checks][contrib-checks] | Met |
| 8.31 Separation of development, test and production environments | Separate compose overlays for dev, e2e and production, each with its own env file. Production runs pinned images and refuses to start without real secrets; Mailpit and lifted rate limits exist only in dev and e2e; staging is a separate deploy. | [compose.yaml][compose-dev]; [compose.test.yaml][compose-test-yaml]; [compose.prod.yaml][compose-prod]; [dev.md][dev]; [Deploy a version][deploy-every] | Met |
| 8.32 Change management | Every change is a PR with a template, Conventional Commit titles, six required checks and one approving review, both enforced by branch protection for everyone but the one admin. The admin's own merges still follow the CONTRIBUTING merge rules (green checks, reviewer verdict). The human merge for hotspots is a CONTRIBUTING rule; releases are SemVer tags on built images; each deploy is logged with its digests; roll back is documented. | [CONTRIBUTING.md][contrib]; [pull_request_template.md][pr-template]; [pr-lint.yml][pr-lint]; [Cut a release][deploy-release]; [Roll back][deploy-rollback] | Met |
| 8.33 Test information | Backend tests start a fresh Postgres in a container and build their data with fixtures; the e2e stack signs up its own users; the only seed is the indicator catalogue. No production data is used in tests; research data leaves only pseudonymised. | [postgres.go][testutil-pg]; [fixtures_account.go][fixtures]; [global-setup.ts][e2e-setup]; [seed][seed] | Met |
| 8.34 Protection of information systems during audit testing | ZAP and load tests run against the local e2e and load-test stacks, never production. The restore check restores into a scratch instance and deletes it; investigating a mistake restores to a separate instance. | [dev.md: D1][dev-e2e]; [dev.md: E][dev-load]; [Scenario C][restore-c] | Met |

## Organisational: not covered by this repo

These 42 controls are about people, premises, suppliers or management. The repo can neither meet nor prove them. Status: **Organisational**.

* **5 Organisational:** 5.1 Policies for information security · 5.2 Information security roles and responsibilities · 5.4 Management responsibilities · 5.5 Contact with authorities · 5.6 Contact with special interest groups · 5.7 Threat intelligence · 5.10 Acceptable use of information and other associated assets · 5.11 Return of assets · 5.12 Classification of information · 5.13 Labelling of information · 5.19 Information security in supplier relationships · 5.20 Addressing information security within supplier agreements · 5.22 Monitoring, review and change management of supplier services · 5.23 Information security for use of cloud services · 5.31 Legal, statutory, regulatory and contractual requirements · 5.32 Intellectual property rights · 5.35 Independent review of information security
* **6 People:** 6.1 Screening · 6.2 Terms and conditions of employment · 6.3 Information security awareness, education and training · 6.4 Disciplinary process · 6.5 Responsibilities after termination or change of employment · 6.6 Confidentiality or non-disclosure agreements · 6.7 Remote working
* **7 Physical:** 7.1 Physical security perimeters · 7.2 Physical entry · 7.3 Securing offices, rooms and facilities · 7.4 Physical security monitoring · 7.5 Protecting against physical and environmental threats · 7.6 Working in secure areas · 7.7 Clear desk and clear screen · 7.8 Equipment siting and protection · 7.9 Security of assets off-premises · 7.10 Storage media · 7.11 Supporting utilities · 7.12 Cabling security · 7.13 Equipment maintenance · 7.14 Secure disposal or re-use of equipment
* **8 Technological, but outside the product:** 8.1 User endpoint devices · 8.7 Protection against malware (the app accepts no file uploads and runs minimal images; endpoint and server anti-malware is an operations choice) · 8.23 Web filtering (only the api and backup containers can reach the internet; filtering people's web access is an IT matter) · 8.30 Outsourced development

Some of these touch the product: the suppliers in 5.19–5.23 are GitHub (code, CI, images), Brevo (OTP e-mail), Google (sign-in), the hosting provider and the off-site backup provider, and the PDPA in 5.31 is behind [NFR-03][requirements]. Contracts, reviews and records for them belong to the organisation.

## Open gaps

What the repo cannot close. Each one has a comment on the issue that explains why. G6, G10 and G11 are closed; see [Resolved gaps](#resolved-gaps).

| # | Controls | Gap | Why not fixed here | Who can close it |
| --- | --- | --- | --- | --- |
| G1 | 5.24, 5.25 | No named incident roles: who is on call, who decides, who tells users and the regulator. | People and duties, not software. The technical steps are in [incident.md][incident]. | Project owner |
| G2 | 5.28, 8.15 | Production container logs now stay in the host journal for a set retention (90 days by default) and survive a container being recreated, but they are not yet kept on a separate system: a breach of the host reaches them. `deploy/logs/setup.sh forward` ships them over TLS once a log host exists. | Needs a second machine or a log service, a retention period and who may read the logs (they hold IP addresses). | Project owner, then turn on forwarding |
| G3 | 5.30, 8.13 | No restore drill is recorded, and staging may run without backups. | A drill is an operations task on a spare host (Scenario A each quarter); the automatic restore check exists. | Operations |
| G4 | 5.29, 8.14 | One host, one Postgres primary, one Valkey: no failover. | A hosting and cost decision. The tiers that hold no state can already run as replicas ([Scalability][ad-scale]). | Project owner |
| G5 | 5.34 | No legal review of the PDPA retention notice and terms is in the repo, and no data protection officer is named. | Legal and organisational. | Project owner |
| G7 | 8.5 | No second factor, not even for admins. | A product decision. It is a Level 2 question in part 1 of the same issue (ASVS 5.0 Level 2). | Product owner |
| G8 | 8.8 | npm dependencies have no CI gate like `govulncheck`, and the images are not scanned. | Being handled in part 1 of the same issue (dependencies and SBOM), so it is not done twice. | Part 1 |
| G9 | 8.16 | No alert rules, alert receiver or monitoring system ship with the repo. The counters are there ([metrics.go][metrics]). | Needs a decision on where Prometheus (or a hosted service) runs and who gets alerts. | Project owner, then an infra issue |

### Resolved gaps

| # | Controls | Gap | How it was closed |
| --- | --- | --- | --- |
| G6 | 6.8 | No way to report a vulnerability. | On 29 Nov 2026 a repository admin turned on GitHub private vulnerability reporting, and [`SECURITY.md`][security-md] explains how to use it. |
| G10 | 8.29 | `zap` was not a required check. | On 29 Nov 2026 a repository admin made `zap` a required check on `main`. The active scan is still only a proposal. |
| G11 | 8.4, 8.32 | Branch protection required no approving review. | On 29 Nov 2026 a repository admin made `main` require one approving review. |

[ad]: ../specs/architecture/cre-architecture-decisions.md
[security-md]: ../../SECURITY.md
[ad-net]: ../specs/architecture/cre-architecture-decisions.md#networking--routing
[ad-db]: ../specs/architecture/cre-architecture-decisions.md#database
[ad-accounts]: ../specs/architecture/cre-architecture-decisions.md#accounts-sign-in-sessions
[ad-authz]: ../specs/architecture/cre-architecture-decisions.md#authorisation-and-deletion
[ad-audit]: ../specs/architecture/cre-architecture-decisions.md#audit-log
[ad-backup]: ../specs/architecture/cre-architecture-decisions.md#backup-and-recovery-optional
[ad-data]: ../specs/architecture/cre-architecture-decisions.md#data-placement
[ad-scale]: ../specs/architecture/cre-architecture-decisions.md#scalability
[requirements]: ../specs/requirements/cre-requirements-usecase.tex
[agents]: ../../AGENTS.md
[contrib]: ../../CONTRIBUTING.md
[contrib-checks]: ../../CONTRIBUTING.md#required-checks
[contrib-merge]: ../../CONTRIBUTING.md#merge-rules
[codeowners]: ../../.github/CODEOWNERS
[pr-template]: ../../.github/pull_request_template.md
[dependabot]: ../../.github/dependabot.yml
[ci]: ../../.github/workflows/ci.yml
[ci-e2e]: ../../.github/workflows/ci-e2e.yml
[pr-lint]: ../../.github/workflows/pr-lint.yml
[release]: ../../.github/workflows/release.yml
[golangci]: ../../backend/.golangci.yml
[dockerignore]: ../../.dockerignore
[dockerfile-backend]: ../../backend/Dockerfile
[dockerfile-web]: ../../web/Dockerfile
[policies-rl]: policies.md#anti-automation
[policies-deps]: policies.md#dependency-remediation
[dev]: ../runbooks/dev.md
[dev-e2e]: ../runbooks/dev.md#d1-e2e-stack-real-api
[dev-load]: ../runbooks/dev.md#e-load-test
[deploy]: ../runbooks/deploy.md
[deploy-flow]: ../runbooks/deploy.md#how-a-deploy-flows
[deploy-secrets]: ../runbooks/deploy-reference.md#secrets
[deploy-db-roles]: ../runbooks/deploy-reference.md#database-roles
[deploy-clock]: ../runbooks/deploy-reference.md#clock
[deploy-release]: ../runbooks/deploy.md#cut-a-release
[deploy-every]: ../runbooks/deploy.md#deploy-a-version
[deploy-rollback]: ../runbooks/deploy.md#roll-back
[restore]: ../runbooks/restore.md
[restore-c]: ../runbooks/restore.md#scenario-c-restore-check-and-drill
[restore-deleted]: ../runbooks/restore.md#deleted-accounts
[restore-vars]: ../runbooks/restore.md#variables-env
[incident]: ../runbooks/incident.md
[incident-evidence]: ../runbooks/incident.md#2-save-the-evidence-first
[incident-contain]: ../runbooks/incident.md#3-contain
[incident-rotate]: ../runbooks/incident.md#4-rotate-secrets
[incident-learn]: ../runbooks/incident.md#6-close-and-learn
[compose-dev]: ../../deploy/compose/compose.yaml
[compose-test-yaml]: ../../deploy/compose/compose.test.yaml
[compose-prod]: ../../deploy/compose/compose.prod.yaml
[env-prod]: ../../deploy/compose/env.prod.example
[env-dev]: ../../deploy/compose/.env.example
[caddy-prod]: ../../deploy/compose/Caddyfile.prod
[caddy-test]: ../../deploy/test/caddyfile_test.sh
[compose-test]: ../../deploy/test/compose_test.sh
[keys-test]: ../../deploy/test/keys_test.sh
[init-env-test]: ../../deploy/test/init_env_test.sh
[deploy-sh]: ../../deploy/backup/deploy.sh
[deploy-test]: ../../deploy/backup/test/deploy_test.sh
[preflight-test]: ../../deploy/backup/test/preflight_test.sh
[restore-check]: ../../deploy/backup/restore-check.sh
[backup-metrics]: ../../deploy/backup/metrics.sh
[sectest]: ../../backend/internal/securitytest/security_test.go
[sectest-cov]: ../../backend/internal/securitytest/coverage_test.go
[sectest-rl]: ../../backend/internal/securitytest/ratelimit_test.go
[rbac]: ../../backend/internal/http/middleware/rbac.go
[mw-session-test]: ../../backend/internal/http/middleware/session_test.go
[base-test]: ../../backend/internal/http/middleware/base_test.go
[router-test]: ../../backend/internal/http/router_test.go
[metrics]: ../../backend/internal/platform/metrics/metrics.go
[metrics-test]: ../../backend/internal/platform/metrics/metrics_test.go
[dbrole]: ../../backend/internal/platform/dbrole/dbrole.go
[dbrole-test]: ../../backend/internal/platform/dbrole/dbrole_test.go
[config-test]: ../../backend/internal/config/config_test.go
[crypto]: ../../backend/internal/service/auth/register_crypto.go
[register-test]: ../../backend/internal/service/auth/register_test.go
[login-test]: ../../backend/internal/service/auth/login_test.go
[session-test]: ../../backend/internal/service/session/session_test.go
[oidc]: ../../backend/internal/adapter/oidc/oidc.go
[oidc-test]: ../../backend/internal/adapter/oidc/oidc_test.go
[mailer-test]: ../../backend/internal/adapter/mailer/mailer_test.go
[account-test]: ../../backend/internal/http/handler/account/handler_integration_test.go
[admin-users-h-test]: ../../backend/internal/http/handler/admin/users_integration_test.go
[admin-users-s-test]: ../../backend/internal/service/admin/users_integration_test.go
[admin-export-test]: ../../backend/internal/http/handler/admin/export_test.go
[audit-test]: ../../backend/internal/http/handler/admin/audit_integration_test.go
[audit-grants-test]: ../../backend/cmd/migrate/accounts_jobs_audit_test.go
[approle-test]: ../../backend/cmd/migrate/approle_test.go
[app-role-test]: ../../backend/internal/testutil/app_role_test.go
[roles-sql]: ../../backend/migrations/20261124000400_roles.up.sql
[export-test]: ../../backend/internal/worker/export/export_integration_test.go
[sweep-test]: ../../backend/internal/worker/sweep/sweep_test.go
[reports-test]: ../../backend/internal/service/reports/reports_integration_test.go
[contract]: ../../backend/internal/testutil/contract/contract.go
[testutil-pg]: ../../backend/internal/testutil/postgres.go
[fixtures]: ../../backend/internal/testutil/fixtures_account.go
[seed]: ../../backend/internal/seed/
[headers-spec]: ../../e2e/tests/meta/security-headers.spec.ts
[e2e-setup]: ../../e2e/global-setup.ts
[zap]: ../../e2e/zap/scan.sh
[loadtest]: ../../loadtest/RESULTS.md
