<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/cre-logo-full-dark.png">
  <img src="docs/brand/cre-logo-full.png" alt="Construction Risk Expert: assess, analyze, control" width="380">
</picture>

### Construction risk assessment for projects on Thai islands

Answer 55 indicators, then get scores, risk levels, expert advice, a risk plan and a PDF report.

[![ci](https://github.com/suppakorn-tae/cre-website/actions/workflows/ci.yml/badge.svg)](https://github.com/suppakorn-tae/cre-website/actions/workflows/ci.yml)
[![e2e](https://github.com/suppakorn-tae/cre-website/actions/workflows/ci-e2e.yml/badge.svg)](https://github.com/suppakorn-tae/cre-website/actions/workflows/ci-e2e.yml)
[![WCAG 2.2 AA](https://img.shields.io/badge/WCAG_2.2-AA-005A9C?logo=w3c&logoColor=white)](docs/a11y/audit-2026-11.md)
[![OpenAPI 3.1](https://img.shields.io/badge/OpenAPI-3.1-6BA539?logo=openapiinitiative&logoColor=white)](contracts/openapi/openapi.yaml)
[![Conventional Commits](https://img.shields.io/badge/Conventional_Commits-1.0-FE5196?logo=conventionalcommits&logoColor=white)](CONTRIBUTING.md#commits)
<br>
![Go](https://img.shields.io/badge/Go-1.27-00ADD8?logo=go&logoColor=white)
![Next.js](https://img.shields.io/badge/Next.js-16-000000?logo=nextdotjs&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-19-4169E1?logo=postgresql&logoColor=white)
![Docker](https://img.shields.io/badge/Docker_Compose-ready-2496ED?logo=docker&logoColor=white)

[**What it does**](#-what-it-does) · [**Quick start**](#-quick-start) · [**Standards**](#-standards) · [Architecture](docs/architecture.md) · [Features](docs/features.md) · [Docs](#-docs)

</div>

<br>

| 📋 55 indicators | 🎯 5 risk levels | 🧭 5-step flow | 🌗 Light and dark | 🇹🇭 Thai UI, ready for more languages |
| :--------------: | :--------------: | :------------: | :---------------: | :----------------------------------: |

---

## 👀 Glimpse

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dashboard-dark.webp">
  <img src="docs/screenshots/dashboard-light.webp" width="860" alt="Dashboard: project, high-risk indicator and island counts, a risk level donut and a bar chart of H and VH risks per project">
</picture>
</p>

|                                                                                                                                                                                                                                                                              |                                                                                                                                                                                                                                                                                                 |
| :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: |
|       <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/projects-dark.webp"><img src="docs/screenshots/projects-light.webp" alt="Project list with progress, latest version and H and VH counts" width="380"></picture><br>Projects list        | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/assessment-dark.webp"><img src="docs/screenshots/assessment-light.webp" alt="Assessment form with X, y1, y2 and y3 inputs per indicator, grouped by category" width="380"></picture><br>Assessment questionnaire |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/results-dark.webp"><img src="docs/screenshots/results-light.webp" alt="Results overview with a risk level donut and RL, RImax and RM per category" width="380"></picture><br>Results overview |             <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/heatmap-dark.webp"><img src="docs/screenshots/heatmap-light.webp" alt="Heat map of the RM score for every indicator, coloured by risk level" width="380"></picture><br>Results heat map              |

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mobile-dark.webp">
  <img src="docs/screenshots/mobile-light.webp" alt="Results page on a phone: step bar, risk level counts and tabs" width="220">
</picture><br>The same results page on a phone
</p>

The UI is in Thai; screens follow the system theme. These are real screens on mock data, made by [`readme.spec.ts`](e2e/screenshots/readme.spec.ts): run `pnpm --dir e2e run screenshots:readme` to regenerate them.

---

## ✨ What it does

CRE helps people who manage construction projects on Thai islands find which risks matter most, and what to do about them. It scores 55 indicators in 3 dimensions and 11 factors, stores the result when you submit, and turns the high risks into a plan and a PDF report.

|     |                                                                                                                                                           |
| :-: | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 📝  | **Assess**: answer the 55 indicators for a project, with autosave and server-side validation. Each new version starts blank; older ones become read-only. |
| 📊  | **See the risk**: scores stored when you submit (never recalculated), shown as an overview, a table, a heat map and an H/VH list.                         |
| 🧭  | **Plan and report**: expert advice for every H and VH indicator, a strategy for each, and a PDF report built in the background.                           |
| 🛠️  | **Administer**: users, thresholds, advice, a pseudonymised research export and an append-only audit log. Admins never see another user's data.            |
| ♿  | **For everyone**: WCAG 2.2 AA, light and dark themes, from 320 px phones to desktop, Thai UI ready for more languages.                                    |

The full list is in [**docs/features.md**](docs/features.md). How it works inside is in [**docs/architecture.md**](docs/architecture.md).

---

## 🚀 Quick start

> [!TIP]
> **Only working on the UI?** Skip Docker. Run `corepack pnpm install` and then `NEXT_PUBLIC_API_MOCKS=1 corepack pnpm --dir web dev`, and open <http://localhost:3000>. You are signed in as a sample user. Add `CRE_MOCK_ROLE=admin` for the admin area.

**Full stack.** You need Docker with Compose, Go 1.27, and Node 24 (see `.nvmrc`) with corepack.

```sh
# 1. Install
corepack enable
corepack pnpm install --frozen-lockfile

# 2. Configure, then set SESSION_SECRET in the file (e.g. openssl rand -hex 32)
cp deploy/compose/.env.example deploy/compose/.env

# 3. Run
make up
```

Then open **<https://localhost>**. Caddy uses its own local CA, so accept the browser warning once.

| Check                        | Command                                                           |
| ---------------------------- | ----------------------------------------------------------------- |
| Is it up?                    | `curl -k https://localhost/api/v1/healthz`                        |
| Read the e-mails (OTP codes) | Mailpit, see the [dev runbook](docs/runbooks/dev.md#a-full-stack) |
| Stop it                      | `make down`                                                       |

> [!NOTE]
> The api will not start without `SESSION_SECRET` (32 bytes or more). Never commit `.env`. If `db` keeps restarting after a pull (PostgreSQL 19 does not read older data), see [Reset the database](docs/runbooks/dev.md#reset-the-database).

**Other ways to run it:** web only with mocks (no Docker), the backend on your host, end-to-end tests and the load test are in the [dev runbook](docs/runbooks/dev.md#start-here). Production is in the [deploy runbook](docs/runbooks/deploy.md). Commands such as `make gen lint test` are in [Make targets](docs/runbooks/dev.md#make-targets).

---

## 📏 Standards

What the project follows, and where to check it. **Status:** ✅ Met · 🟡 Partial · 🗓️ Planned · ⛔ Not claimed.

### ♿ Accessibility

| Standard                                                                                                                                                    | Status | Proof                                                                                                                                                                                                                                                                                                                                                                   |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------- | :----: | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [![WCAG 2.2 AA](https://img.shields.io/badge/WCAG_2.2-AA-005A9C?logo=w3c&logoColor=white)](https://www.w3.org/TR/WCAG22/) <br>Automated and keyboard audit  |   ✅   | Every page passes axe at 375 and 1280 px, and CI fails on any violation. A manual pass covered keyboard, focus order and visibility, focus not obscured, target size, reflow at 320 px, text spacing, reduced motion and status messages. · [audit](docs/a11y/audit-2026-11.md) · [axe helper](e2e/helpers/a11y.ts) · [CI job `e2e-mock`](.github/workflows/ci-e2e.yml) |
| ![Contrast](https://img.shields.io/badge/Contrast-4.5%3A1_text_·_3%3A1_UI-005A9C?logo=w3c&logoColor=white) <br>Colour contrast, light and dark              |   ✅   | All 142 token pairs pass (text 4.5:1, non-text 3:1). A unit test and a Playwright check gate every change. · [contrast report](docs/a11y/contrast-2026-11.md) · [`contrast-pairs.ts`](web/src/lib/contrast-pairs.ts)                                                                                                                                                    |
| ![Motion](https://img.shields.io/badge/Reduced_motion-respected-005A9C?logo=w3c&logoColor=white) <br>Motion                                                 |   ✅   | Every animation duration drops to 0 ms under `prefers-reduced-motion`. · [`tokens.css`](web/src/styles/tokens.css)                                                                                                                                                                                                                                                      |
| ![Screen readers](https://img.shields.io/badge/Screen_readers-VoiceOver_·_NVDA_·_TalkBack-005A9C?logo=apple&logoColor=white) <br>Screen reader verification |   🗓️   | Planned: a hands-on pass of the assessment and results pages, and a check that status messages are spoken. Names, roles and live regions are already in place (WCAG 4.1.2, 4.1.3 pass). · [audit, last row](docs/a11y/audit-2026-11.md)                                                                                                                                 |

### 🔒 Security and privacy

| Standard                                                                                                                                    | Status | Proof                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ------------------------------------------------------------------------------------------------------------------------------------------- | :----: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| ![HTTPS](https://img.shields.io/badge/HTTPS-only-2E7D32?logo=letsencrypt&logoColor=white) <br>TLS from Caddy                                |   ✅   | NFR-01 · [`Caddyfile`](deploy/compose/Caddyfile) · [`Caddyfile.prod`](deploy/compose/Caddyfile.prod)                                                                                                                                                                                                                                                                                                                                                       |
| ![Argon2id](https://img.shields.io/badge/Passwords-Argon2id-2E7D32?logo=owasp&logoColor=white) <br>OWASP minimum profile (19 MiB, 2 passes) |   ✅   | NFR-02 · [`register_crypto.go`](backend/internal/service/auth/register_crypto.go)                                                                                                                                                                                                                                                                                                                                                                          |
| ![PDPA](https://img.shields.io/badge/Privacy-Thai_PDPA-2E7D32) <br>Privacy by design                                                        |   🟡   | Pseudonymised export, account deletion and a notice at sign-up. No legal review in the repo. · NFR-03, BR-14, UC-18 · [pseudonymisation test](backend/internal/worker/export/export_integration_test.go) · [deletion test](backend/internal/http/handler/account/handler_integration_test.go) · [deleted accounts in backups](docs/runbooks/restore.md#deleted-accounts)                                                                                   |
| ![Headers](https://img.shields.io/badge/Security_headers-CSP_·_HSTS_·_frame--ancestors-2E7D32) <br>HTTP security headers                    |   ✅   | Nonce-based CSP on every page and deny-all on the api, HSTS with `includeSubDomains`, `X-Frame-Options`, `nosniff`, referrer and permissions policies. A shell test checks the Caddyfiles and every e2e spec fails on a CSP violation. · [`Caddyfile.prod`](deploy/compose/Caddyfile.prod) · [`proxy.ts`](web/src/proxy.ts) · [`caddyfile_test.sh`](deploy/test/caddyfile_test.sh) · [`security-headers.spec.ts`](e2e/tests/meta/security-headers.spec.ts) |
| ![ISO/IEC 27001](https://img.shields.io/badge/ISO%2FIEC_27001:2022-Annex_A_mapped-1F4E79) <br>ISO/IEC 27001:2022 Annex A, mapped            |   🟡   | **A mapping, not a certification:** 27001 certifies an organisation's management system, not an app, and no auditor has reviewed this. Of the 93 controls, 51 apply to the software (39 met, 11 partly met, 1 not met) and 42 are organisational. 8 open gaps are listed (3 more are resolved). · [`iso27001-annex-a.md`](docs/security/iso27001-annex-a.md)                                                                                               |
| ![OWASP Top 10](https://img.shields.io/badge/OWASP-Top_10:2025-000000?logo=owasp&logoColor=white) <br>OWASP Top 10, mapped                  |   ✅   | Each of the ten 2025 categories maps to code, tests and ASVS rows, with what is left. · [`owasp-top-10.md`](docs/security/owasp-top-10.md)                                                                                                                                                                                                                                                                                                                 |
| ![OWASP ASVS L1](https://img.shields.io/badge/OWASP-ASVS_5.0_L1-000000?logo=owasp&logoColor=white) <br>OWASP ASVS Level 1                   |   ✅   | 70 rows: 54 pass (3 by review), 16 not applicable, 0 fail. · [`asvs-l1.md`](docs/security/asvs-l1.md) · [policies](docs/security/policies.md)                                                                                                                                                                                                                                                                                                              |
| ![gosec](https://img.shields.io/badge/Go_scans-gosec_·_govulncheck-000000?logo=go&logoColor=white) <br>Go security scans                    |   ✅   | `gosec` runs in golangci-lint and `govulncheck` fails the required `backend` job on a reachable vulnerability. · [`ci.yml`](.github/workflows/ci.yml) · [`.golangci.yml`](backend/.golangci.yml)                                                                                                                                                                                                                                                           |
| ![ZAP](https://img.shields.io/badge/DAST-OWASP_ZAP_baseline-000000?logo=owasp&logoColor=white) <br>DAST: OWASP ZAP baseline                 |   ✅   | Passive ZAP baseline scan of the public and signed-in pages, plus the api scan on the OpenAPI contract, against the e2e stack. The `zap` job fails on any medium or high alert. · [`e2e/zap`](e2e/zap/scan.sh) · [`ci-e2e.yml`](.github/workflows/ci-e2e.yml)                                                                                                                                                                                              |
| ![OWASP ASVS L2](https://img.shields.io/badge/OWASP-ASVS_5.0_L2-000000?logo=owasp&logoColor=white) <br>OWASP ASVS Level 2                   |   🟡   | The 183 rows Level 2 adds: 130 pass (14 by review), 51 not applicable, 2 fail. No MFA is an accepted risk (product owner, 29 Nov 2026); the other fail needs an infra decision (off-host logs). · [`asvs-l2.md`](docs/security/asvs-l2.md) · [policies](docs/security/policies.md)                                                                                                                                                                         |

### 🧱 Engineering

| Standard                                                                                                                                                                                        | Status | Proof                                                                                                                                                                                                                                                                                                                     |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [![OpenAPI 3.1](https://img.shields.io/badge/OpenAPI-3.1-6BA539?logo=openapiinitiative&logoColor=white)](contracts/openapi/openapi.yaml) <br>Contract first                                     |   ✅   | Spectral lint. Handler tests check responses against the spec, and stale generated code fails CI. · [contract helper](backend/internal/testutil/contract/contract.go) · [`ci.yml`](.github/workflows/ci.yml)                                                                                                              |
| [![Conventional Commits](https://img.shields.io/badge/Conventional_Commits-1.0-FE5196?logo=conventionalcommits&logoColor=white)](https://www.conventionalcommits.org/) <br>Commit and PR titles |   ✅   | commitlint and the PR title check are required. · [`commitlint.config.js`](commitlint.config.js) · [`pr-lint.yml`](.github/workflows/pr-lint.yml)                                                                                                                                                                         |
| [![k6](https://img.shields.io/badge/Performance-p95_<_1_s-7D64FF?logo=k6&logoColor=white)](loadtest/RESULTS.md) <br>Interactive requests                                                        |   ✅   | Met at 100 virtual users, 2 api replicas, on a 2 vCPU host. · NFR-04 · [`loadtest/RESULTS.md`](loadtest/RESULTS.md)                                                                                                                                                                                                       |
| ![Backups](https://img.shields.io/badge/Backups-RPO_5_min_·_RTO_4_h-4169E1?logo=postgresql&logoColor=white) <br>Recovery targets                                                                |   🟡   | The procedure and an automatic restore check exist when `BACKUP_ENABLED=true`. No recorded drill yet. · [architecture decisions](docs/specs/architecture/cre-architecture-decisions.md#backup-and-recovery-optional) · [restore runbook](docs/runbooks/restore.md) · [`restore-check.sh`](deploy/backup/restore-check.sh) |

Spec IDs (NFR, BR, UC) are in the [requirements](docs/specs/requirements/cre-requirements-usecase.tex), with the PDF next to it.

---

## 📚 Docs

Everything is listed, by role, in [**docs/README.md**](docs/README.md). The most used pages:

|     |                                                                                                                                                                                                |
| :-: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 🧭  | [**Architecture**](docs/architecture.md): containers, a request end to end, sign-in, scoring, jobs, the data model and the code layout                                                         |
| ➕  | [**Add a feature**](docs/guides/add-a-feature.md) and the [**API guide**](docs/guides/api.md)                                                                                                  |
| 📖  | [**Glossary**](docs/glossary.md): RL, RI, RM, the levels and the 11 factors, in English and Thai                                                                                               |
| 💻  | [**Dev runbook**](docs/runbooks/dev.md): five ways to run the app, a local admin account and troubleshooting by symptom                                                                        |
| 🚢  | [**Deploy runbook**](docs/runbooks/deploy.md), with the [reference](docs/runbooks/deploy-reference.md), [restore](docs/runbooks/restore.md) and [incident](docs/runbooks/incident.md) runbooks |
| ⚙️  | [**CI runbook**](docs/runbooks/ci.md): what runs on a PR, required checks, releases and what to do when CI fails                                                                               |
| 🗂️  | [**Repo structure**](docs/repo-structure.md): what each folder does and where new code goes                                                                                                    |
| 📐  | [**Specs**](docs/specs/README.md): requirements, risk engine, architecture, database, UX/UI. **The source of truth.**                                                                          |
| ♿  | [**Accessibility**](docs/a11y/audit-2026-11.md): WCAG 2.2 AA audit and the [contrast report](docs/a11y/contrast-2026-11.md)                                                                    |
| 🎨  | [**Brand**](docs/brand/README.md): logo, mark and app icons                                                                                                                                    |
| 🤝  | [**CONTRIBUTING.md**](CONTRIBUTING.md) · [**SECURITY.md**](SECURITY.md) · [**AGENTS.md**](AGENTS.md): branches and PRs, reporting a vulnerability, rules for coding agents                     |

## 📄 License

Proprietary. Copyright © 2026 Mr. Suppakorn Krabtong (Tae) and Ms. Paramee Bheganan (Pammy). Mr. Torsak Chollatarn holds an exclusive, unrestricted licence to use it for any purpose, and owns the logo, branding and the data he provided. See [LICENSE](LICENSE).

<div align="center">
<br>
<sub>Construction Risk Expert · assess · analyze · control</sub>
</div>
