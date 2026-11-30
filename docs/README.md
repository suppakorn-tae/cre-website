# Documentation

Everything written about Construction Risk Expert (CRE) lives here or is linked from here. Find your role, follow the arrows, then use the table to see every page.

## Start here

| I am                           | I want to                              | Read                                                                                         |
| ------------------------------ | -------------------------------------- | -------------------------------------------------------------------------------------------- |
| A new developer                | Run the app today                      | [README quick start](../README.md#-quick-start), then the [dev runbook](runbooks/dev.md)     |
| A new developer                | Understand how it works                | [Architecture](architecture.md), then the [glossary](glossary.md)                            |
| A developer with a task        | Add a feature                          | [Add a feature](guides/add-a-feature.md), then [CONTRIBUTING](../CONTRIBUTING.md)            |
| A developer or a client author | Call the API                           | [API guide](guides/api.md) and the [contract](../contracts/openapi/openapi.yaml)             |
| A developer                    | Find where code goes                   | [Repo structure](repo-structure.md)                                                          |
| A reviewer or release owner    | Know what CI checks, and merge         | [CI runbook](runbooks/ci.md), then [Merge rules](../CONTRIBUTING.md#merge-rules)             |
| An operator                    | Put a version on a server              | [Deploy runbook](runbooks/deploy.md), then the [reference](runbooks/deploy-reference.md)     |
| An operator                    | Back up, restore or handle an incident | [Restore runbook](runbooks/restore.md), [Incident runbook](runbooks/incident.md)             |
| A security reviewer            | See what is covered                    | [Security policies](security/policies.md) and the [standards table](../README.md#-standards) |
| Product, spec or design        | Check what the system must do          | [Specs](specs/README.md)                                                                     |
| Anyone                         | Look up a word                         | [Glossary](glossary.md)                                                                      |

```mermaid
flowchart LR
    dev(["New developer"]) --> readme["README<br/>quick start"]
    readme --> devrb["Dev runbook"]
    dev --> arch["Architecture"]
    arch --> gloss["Glossary"]
    arch --> repo["Repo structure"]
    dev --> task(["Developer with a task"])
    task --> addf["Add a feature"]
    task --> api["API guide"]
    addf --> contrib["CONTRIBUTING"]
    contrib --> ci["CI runbook"]

    ops(["Operator"]) --> deploy["Deploy runbook"]
    deploy --> ref["Deploy reference"]
    ops --> restore["Restore runbook"]
    ops --> inc["Incident runbook"]

    sec(["Security reviewer"]) --> pol["Security policies"]
    pol --> asvs["ASVS L1, L2<br/>OWASP Top 10<br/>ISO 27001"]
    sec --> inc

    prod(["Product, spec, design"]) --> specs["Specs"]
    prod --> a11y["Accessibility reports"]
    specs --> arch
```

## Every page

### Understand it

| Page                                   | What it gives you                                                                                             |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| [architecture.md](architecture.md)     | Containers and networks, a request end to end, sign-in, scoring, background jobs, the data model, code layout |
| [glossary.md](glossary.md)             | Risk terms (RL, RI, RM, levels, factors), product terms and tooling terms                                     |
| [features.md](features.md)             | What CRE does for assessors and administrators, and the user journey                                          |
| [repo-structure.md](repo-structure.md) | Every folder, what it does and where new code goes                                                            |

### Build it

| Page                                                                       | What it gives you                                                          |
| -------------------------------------------------------------------------- | -------------------------------------------------------------------------- |
| [guides/add-a-feature.md](guides/add-a-feature.md)                         | One change from contract to e2e test, with a real feature as the example   |
| [guides/api.md](guides/api.md)                                             | Auth, CSRF, errors, rate limits, paging, jobs and how to read the contract |
| [../CONTRIBUTING.md](../CONTRIBUTING.md)                                   | Branches, commits, PRs, required checks, merge rules                       |
| [../AGENTS.md](../AGENTS.md)                                               | Rules for coding agents: the loop for one issue, hard rules, ownership     |
| [../web/README.md](../web/README.md)                                       | Styling rules for the web app: tokens, Tailwind, icons, Radix              |
| [../web/AGENTS.md](../web/AGENTS.md)                                       | A note that Next.js 16 differs from older versions, for coding agents      |
| [../.github/pull_request_template.md](../.github/pull_request_template.md) | The PR template                                                            |

### Run it

| Page                                                         | What it gives you                                                                |
| ------------------------------------------------------------ | -------------------------------------------------------------------------------- |
| [runbooks/dev.md](runbooks/dev.md)                           | Five ways to run the app on your machine, a local admin account, troubleshooting |
| [runbooks/ci.md](runbooks/ci.md)                             | What runs on a PR, required checks, the release pipeline, fixing a red check     |
| [runbooks/deploy.md](runbooks/deploy.md)                     | Set up a server, cut a release, deploy, roll back, troubleshoot                  |
| [runbooks/deploy-reference.md](runbooks/deploy-reference.md) | Secrets, internal TLS, database roles, DNS, logs, settings and by-hand steps     |
| [runbooks/restore.md](runbooks/restore.md)                   | Backups, restoring the database and reports, drills                              |
| [runbooks/incident.md](runbooks/incident.md)                 | What to do on the server in a security event                                     |
| [../loadtest/RESULTS.md](../loadtest/RESULTS.md)             | The latest load test numbers                                                     |

### Specs (the source of truth)

| Page                                                                                                                                                                                 | What it gives you                                                                            |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------- |
| [specs/README.md](specs/README.md)                                                                                                                                                   | The index of the specs and the rules for changing them                                       |
| [Requirements and use cases](specs/requirements/cre-requirements-usecase.pdf)                                                                                                        | Scope: use cases, requirements, business rules                                               |
| [Risk engine and indicators](specs/risk-engine/cre-risk-engine-and-indicators-v1.1.pdf)                                                                                              | Scoring, the 55 indicators, thresholds, advice                                               |
| [Use case diagram](specs/requirements/cre-usecase-diagram.pdf)                                                                                                                       | Who does what: the actors and use cases on one page                                          |
| [ER overview](specs/database/figures/er-overview.pdf)                                                                                                                                | The database tables and their relations on one page                                          |
| [Architecture decisions](specs/architecture/cre-architecture-decisions.md)                                                                                                           | Stack, networks, sessions, jobs, backup and deployment decisions                             |
| [Database design](specs/database/cre-database-design-v1.pdf)                                                                                                                         | Tables, keys, checks, indexes, write paths                                                   |
| [Hi-fi UI](specs/ux-ui/CRE-hifi-ui.drawio), [wireframes](specs/ux-ui/CRE-wireframes.drawio), [user flow](specs/user-flow/cre-userflow.drawio)                                        | Screens and navigation. Open `.drawio` files at [app.diagrams.net](https://app.diagrams.net) |
| [UI review, 26 Nov](specs/ux-ui/feedback/2026-11-26/README.md), [27 Nov](specs/ux-ui/feedback/2026-11-27/README.md), [dark palette](specs/ux-ui/feedback/2026-11-27/dark-palette.md) | Review comments, and the approved dark palette                                               |

### Prove it

| Page                                                         | What it gives you                                                   |
| ------------------------------------------------------------ | ------------------------------------------------------------------- |
| [security/policies.md](security/policies.md)                 | Written security rules that ASVS asks for                           |
| [security/asvs-l1.md](security/asvs-l1.md)                   | OWASP ASVS 5.0 Level 1, row by row                                  |
| [security/asvs-l2.md](security/asvs-l2.md)                   | The rows Level 2 adds                                               |
| [security/owasp-top-10.md](security/owasp-top-10.md)         | OWASP Top 10:2025 mapped to code and tests                          |
| [security/iso27001-annex-a.md](security/iso27001-annex-a.md) | ISO/IEC 27001:2022 Annex A mapping (a mapping, not a certification) |
| [../SECURITY.md](../SECURITY.md)                             | How to report a vulnerability privately                             |
| [a11y/audit-2026-11.md](a11y/audit-2026-11.md)               | WCAG 2.2 AA audit                                                   |
| [a11y/contrast-2026-11.md](a11y/contrast-2026-11.md)         | Colour contrast report, light and dark                              |

### Brand

| Page                               | What it gives you                                    |
| ---------------------------------- | ---------------------------------------------------- |
| [brand/README.md](brand/README.md) | The logo, mark and app icons, and where each is used |

## Keep it true

- A fact in a page must match the code. If you change behaviour, change the page in the same PR.
- Specs change in their own PR (`docs(repo): ...`), never inside a feature PR.
- Use short sentences, a "Start here" table at the top, and put reference detail at the end. Runbooks give numbered steps with a `Check:` line after each.
- Do not put issue keys or spec codes in text that users read.
- Check Markdown before you push: `pnpm --dir web exec prettier --check <file>`.
