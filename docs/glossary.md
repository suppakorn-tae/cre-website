# Glossary

The words this project uses, for the risk method, the product and the tooling. Domain terms come from the [risk engine spec](specs/risk-engine/cre-risk-engine-and-indicators-v1.1.pdf) and the Thai message catalogue in [`web/messages/th/`](../web/messages/th). Technical terms come from the code and the runbooks.

## Start here

| I want to know                                  | Go to                                     |
| ----------------------------------------------- | ----------------------------------------- |
| What RL, RI, RM and the levels mean             | [Scores and levels](#scores-and-levels)   |
| What the 3 dimensions and 11 factors are        | [What is assessed](#what-is-assessed)     |
| What a project, version or plan is              | [Product terms](#product-terms)           |
| Who can do what                                 | [Accounts and roles](#accounts-and-roles) |
| What OTP, CSRF or a job means                   | [Technical terms](#technical-terms)       |
| What hotspot, `ci-ok` or a contract issue means | [Workflow terms](#workflow-terms)         |

How a score is made, in one line: answers `X`, `y1`, `y2`, `y3` become `RL`, `RI_C`, `RI_T` and `RI_E`; the biggest impact is `RI_max`; then `RM = √(RL × RI_max)`; then `RM` gives the level.

```mermaid
flowchart LR
    X --> RL
    y1 --> RIC["RI_C"]
    y2 --> RIT["RI_T"]
    y3 --> RIE["RI_E"]
    RIC --> RImax["RI_max"]
    RIT --> RImax
    RIE --> RImax
    RL --> RM
    RImax --> RM
    RM --> level["Level<br/>VL, L, M, H, VH"]
```

## Scores and levels

Code and files write `RI_C`; the screens write RI with a subscript (RI<sub>C</sub>). Scores run from 1 to 5.

| Term                               | Meaning                                                                                                                                                              |
| ---------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Indicator (ตัวชี้วัด)                  | One risk to rate. There are 55, each with a code such as `EC-MG-1`. The user answers four things for each                                                            |
| `X`                                | How often or how much the risk event happens, as a number in the indicator's own unit (for example events per month). Shown as "ความถี่ของเหตุการณ์". Never negative     |
| `y1`                               | Impact to cost. An amount in baht, or a percentage of the project value. Enter 0 when the impact is negligible                                                       |
| `y2`                               | Impact to time. A number of days, or a percentage of the project duration                                                                                            |
| `y3`                               | Impact to the environment. One or more of the options A to I (A, "very little impact", is used alone)                                                                |
| Complete indicator                 | An indicator with `X`, `y1`, `y2` and `y3` all given. Only complete indicators get a score                                                                           |
| RL, Risk Likelihood                | The score of `X`, 1 to 5. How likely the risk is                                                                                                                     |
| `RI_C`, Risk Impact on cost        | The score of `y1`, 1 to 5. Thresholds are shared by all indicators                                                                                                   |
| `RI_T`, Risk Impact on time        | The score of `y2`, 1 to 5. Thresholds are shared by all indicators                                                                                                   |
| `RI_E`, Risk Impact on environment | The highest score among the ticked `y3` options (A to C score 1, D and E 2, F 3, G 4, H and I 5)                                                                     |
| `RI_max`                           | The largest of `RI_C`, `RI_T` and `RI_E`. One severe impact is enough to raise it                                                                                    |
| RM, Risk Magnitude                 | `√(RL × RI_max)`, from 1 to 5. The number the level is read from. Shown as "ขนาดความเสี่ยง"                                                                            |
| Thresholds a to e                  | Five increasing numbers that turn a value into a 1 to 5 score by straight-line steps. Each indicator has its own set for `X`; `RI_C` and `RI_T` share one table each |
| Inverse indicator                  | An indicator where a lower value means higher risk (thresholds decrease). There are four: EC-MG-5, EC-CO-5, EC-RS-1 and EV-EV-4                                      |
| Three-threshold indicator          | An indicator with only a, b, c (EC-HS-2, EC-HS-5) or only c, d, e (EC-HS-1, EC-HS-3, SO-PL-1, EV-EV-2, EV-EV-3)                                                      |
| Rounding                           | Scores are rounded to 2 decimals and `RM` to 3 by default (`SCORE_DECIMALS`, `RM_DECIMALS`). The level is read from the rounded `RM`                                 |
| Level (ระดับความเสี่ยง)               | The risk class of an indicator, from `RM`. See the table below. A value exactly on a border takes the higher level                                                   |
| Advice list                        | Expert advice for an H or VH indicator. Four lists exist per indicator: RL, `RI_C`, `RI_T`, `RI_E`, 1 to 5 measures each                                             |
| Strategy (กลยุทธ์)                   | What the user chooses to do about an H or VH indicator: reduce, transfer, avoid or accept                                                                            |

### Levels

| Level | Thai name (as shown) | `RM` range            | Advice? |
| ----- | -------------------- | --------------------- | ------- |
| VL    | ความเสี่ยงต่ำมาก        | 1 up to but not 1.5   | No      |
| L     | ความเสี่ยงต่ำ           | 1.5 up to but not 2.5 | No      |
| M     | ความเสี่ยงปานกลาง      | 2.5 up to but not 3.5 | No      |
| H     | ความเสี่ยงสูง           | 3.5 up to but not 4.5 | Yes     |
| VH    | ความเสี่ยงสูงมาก        | 4.5 to 5              | Yes     |

Which advice list shows for an H or VH indicator: the RL list when `RL ≥ RI_max`, otherwise the list of each impact that equals `RI_max`.

### Strategies

| Code       | Thai name (as shown) | Meaning                                                 |
| ---------- | -------------------- | ------------------------------------------------------- |
| `REDUCE`   | ลดความเสี่ยง           | Lower the likelihood or impact with preventive controls |
| `TRANSFER` | โอนความเสี่ยง          | Pass the risk on through insurance or a contract        |
| `AVOID`    | หลีกเลี่ยงความเสี่ยง      | Avoid the activity that causes the risk                 |
| `ACCEPT`   | ยอมรับความเสี่ยง        | Accept it and watch it closely                          |

## What is assessed

The 55 indicators form a tree: 3 dimensions (ด้าน), 11 factors (ปัจจัย, the "risk areas") and 5 indicators in each factor. A factor's code is its dimension and two letters; an indicator's code adds a number, such as `EC-MG-1`. The Thai names below are the catalogue's, shown in the screens.

| Dimension (Thai)                | Factor code | Factor (English)    | Factor (Thai)         |
| ------------------------------- | ----------- | ------------------- | --------------------- |
| EC, Economic (ด้านเศรษฐกิจ)       | `EC-MG`     | Management          | ด้านการจัดการ           |
|                                 | `EC-TC`     | Technic             | ด้านทางเทคนิค           |
|                                 | `EC-CO`     | Construction        | ด้านการก่อสร้าง          |
|                                 | `EC-RS`     | Resource            | ด้านทรัพยากรที่เกี่ยวข้อง    |
|                                 | `EC-HS`     | Health and safety   | ด้านสุขภาพและความปลอดภัย |
| SO, Social (ด้านสังคม)            | `SO-CL`     | Contract and law    | ด้านตามสัญญาและกฎหมาย   |
|                                 | `SO-EF`     | Economy and finance | ด้านเศรษฐกิจและการเงิน   |
|                                 | `SO-SO`     | Society             | ด้านสังคม               |
|                                 | `SO-PL`     | Politic             | ด้านทางการเมือง         |
| EV, Environmental (ด้านสิ่งแวดล้อม) | `EV-SC`     | Site conditions     | ด้านเงื่อนไขของไซต์       |
|                                 | `EV-EV`     | Environmental       | ด้านสิ่งแวดล้อม           |

The seed files in [`backend/seed/`](../backend/seed) hold every indicator with its question, unit and thresholds. They are a copy of [`docs/specs/risk-engine/`](specs/risk-engine); change them together.

### Environmental options (`y3`)

| Option | Effect (Thai)                                   | Score |
| ------ | ----------------------------------------------- | ----- |
| A      | มีผลกระทบน้อยมาก                                  | 1     |
| B      | ประสิทธิภาพของเครื่องมือ                             | 1     |
| C      | การกองเก็บวัสดุที่ไม่สะดวกต่อการนำไปใช้                 | 1     |
| D      | การเพิ่มขยะ สะสมขยะ และกำจัดขยะ                    | 2     |
| E      | ขยะที่เกิดจากการรื้อถอน แยก ฝังกลบ จากขั้นตอนการก่อสร้าง  | 2     |
| F      | มลพิษในเขตก่อสร้าง เสียง ฝุ่น กลิ่น ขยะ ดินโคลน          | 3     |
| G      | ไม่รักษากฎระเบียบข้อบังคับท้องถิ่น เกี่ยวกับสิ่งแวดล้อม        | 4     |
| H      | การเปลี่ยนแปลงภูมิประเทศ รอบสถานที่ และภายในพื้นที่ก่อสร้าง | 5     |
| I      | น้ำท่วม ดินสไลด์ ฐานรากโครงสร้าง                     | 5     |

## Product terms

| Term                            | Meaning                                                                                                                                                                                                             |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Assessment (การประเมิน)          | Answering the 55 indicators of one version and submitting them                                                                                                                                                      |
| Project (โครงการ)               | A construction project: name, a 3 to 4 character nickname (ชื่อเล่นโครงการ), island, type, value in baht, start and end dates and progress. Each user can own a limited number (`MAX_PROJECTS_PER_USER`, 3 by default) |
| Island (เกาะ)                   | Where the project is. One of eight values: Koh Tao, Koh Samui, Koh Phangan, Koh Phi Phi, Koh Lanta, Koh Chang, Koh Kood, or other (เกาะเต่า, เกาะสมุย, เกาะพะงัน, เกาะพีพี, เกาะลันตา, เกาะช้าง, เกาะกูด, อื่น ๆ)             |
| Project type (ประเภทโครงการ)    | One of building, pier, road, utilities, coastal or other (อาคาร / ที่พัก, ท่าเรือ, ถนน / โครงสร้างพื้นฐาน, ระบบสาธารณูปโภค, โครงสร้างชายฝั่ง, อื่น ๆ)                                                                             |
| Progress                        | The project's current percent complete, 0 to 100. Recorded at each submit                                                                                                                                           |
| Version (เวอร์ชัน)                | One assessment of a project at a point in time, numbered 1, 2, 3. A project has a limited number (`MAX_VERSIONS_PER_PROJECT`, 36 by default). Starts blank                                                          |
| Draft and submitted             | The two states of a version (ฉบับร่าง, ส่งแล้ว). Scores exist only after a submit                                                                                                                                       |
| Read-only version (อ่านอย่างเดียว) | Only the latest version can be edited or submitted. When a newer version is made, the older one becomes read-only for good                                                                                          |
| Snapshot                        | What a version freezes when it is created: the project value and dates, the rounding and every threshold. Later edits never change old results. Not a user-facing word                                              |
| Submission                      | One submit of a version. Its scores are stored and never recalculated. A report is made for the latest submission                                                                                                   |
| Results (ผลการประเมิน)           | The stored scores of a submitted version, in four views: overview (ภาพรวม), detail table (ตารางรายละเอียด), heat map and an H / VH only list                                                                         |
| Heat map                        | A grid of the `RM` of every indicator, coloured by level                                                                                                                                                            |
| Plan (แผนจัดการ)                 | Step 4: the risk plan. Advice for each H and VH indicator and the strategy the user picks for it                                                                                                                    |
| Report (รายงาน)                 | Step 5: a PDF of the results and plan, built in the background                                                                                                                                                      |
| Compare                         | Version-to-version trends and `RM` per indicator for one project                                                                                                                                                    |
| Dashboard                       | Counts and charts over the user's projects: levels, H and VH per project, islands                                                                                                                                   |
| The five steps                  | The flow bar in the app: project data (ข้อมูลโครงการ), assessment (ประเมินความเสี่ยง), results, plan, report                                                                                                             |
| Catalogue                       | The fixed content of the assessment: dimensions, factors, indicators, options, thresholds and advice, loaded by `migrate` and edited by admins                                                                      |
| Research export                 | An admin download: a pseudonymised ZIP for research, with no e-mail or Google id. Valid for 7 days                                                                                                                  |

## Accounts and roles

| Term            | Meaning                                                                                                                                              |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| User            | The default role. Sees and edits only their own projects                                                                                             |
| Admin           | Manages users, advice and thresholds, and exports. Sees project and version counts, never another user's data                                        |
| Account status  | `active`, `deactivated` (cannot sign in) or `deleted` (anonymised: no e-mail, password or Google id, rows kept)                                      |
| Pseudonym       | A unique name made for every account at sign-up. Exports use it instead of the e-mail, so one person's projects stay linked without identifying them |
| Audit log       | A record of every admin action with old and new values. Append-only for the app                                                                      |
| Session version | A number on the account. Raising it ends every session of that account                                                                               |

## Technical terms

| Term                        | Meaning                                                                                                                                      |
| --------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| OTP                         | One-time password: a 6-digit code sent by e-mail at sign-up and for a password reset. Valid 10 minutes, locked after more than 5 wrong tries |
| Google sign-in              | OpenID Connect with Google. The api keeps the state, nonce and PKCE verifier in Valkey while the user is at Google                           |
| Session cookie              | `__Host-cre_session`: a signed token that names the account and its session version                                                          |
| CSRF token                  | A random value in a cookie and in the `X-CSRF-Token` header. Proves a write came from our pages                                              |
| `RealIP`, `TRUSTED_PROXIES` | The api believes `X-Forwarded-For` only from the addresses in `TRUSTED_PROXIES` (Caddy). This gives the real client address                  |
| Contract                    | The OpenAPI files in `contracts/openapi/`. The single source of the API shape                                                                |
| `make gen`                  | Regenerates code from the contract, the SQL and the migrations. Generated files are committed                                                |
| sqlc                        | Turns SQL files in `dal/queries/` into typed Go                                                                                              |
| oapi-codegen                | Generates Go types and response helpers from the contract                                                                                    |
| openapi-fetch               | The typed TypeScript client for the contract                                                                                                 |
| TanStack Query              | The web app's data layer: caches and refetches api calls                                                                                     |
| next-intl                   | Loads the Thai message catalogue. All user-facing text comes from it                                                                         |
| MSW                         | Mock Service Worker. Answers api calls in the browser and in tests, so the UI runs without a backend (mock mode)                             |
| Mock mode                   | Running the web app with `NEXT_PUBLIC_API_MOCKS=1`: no backend, MSW answers                                                                  |
| Job                         | A background task (a PDF report or an export) with a status: `queued`, `running`, `done`, `failed` or `expired`                              |
| asynq                       | The Go job queue library. It keeps its queues (`reports`, `exports`, `maintenance`) in Valkey                                                |
| Worker                      | The program that runs jobs                                                                                                                   |
| Valkey                      | The Redis-compatible store for sessions, rate limits, one-time codes, the job queue and caches                                               |
| RustFS                      | The S3-compatible file store for reports and exports                                                                                         |
| Gotenberg                   | The service that turns HTML into a PDF                                                                                                       |
| Caddy                       | The reverse proxy: TLS, security headers and routing                                                                                         |
| Mailpit                     | A fake mail server for development. Read one-time codes there                                                                                |
| `keys`                      | A one-off container that makes the internal CA and passwords                                                                                 |
| Internal CA                 | The small certificate authority that secures every hop on `private-net`                                                                      |
| testcontainers              | Starts real PostgreSQL and Valkey in Docker for integration tests                                                                            |
| Contract test               | A handler test that checks the response against the OpenAPI file                                                                             |
| pgBackRest                  | The PostgreSQL backup tool. WAL is the write-ahead log it archives                                                                           |
| RPO, RTO                    | How much data you may lose (5 minutes) and how long a restore may take (4 hours)                                                             |
| PITR                        | Point-in-time recovery: restore the database to a chosen moment                                                                              |
| SBOM                        | Software bill of materials: the list of components a release is built from                                                                   |
| WCAG 2.2 AA                 | The accessibility standard the UI meets. The axe tool checks every page in CI                                                                |
| ASVS, OWASP                 | Security checklists the project maps itself to, in [`docs/security/`](security/policies.md)                                                  |
| ZAP                         | OWASP's scanner. CI runs a passive scan against the full stack                                                                               |

## Workflow terms

| Term                 | Meaning                                                                                                                                                                 |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Issue key (`IO-<n>`) | The id of a Linear issue. Branches, commits and PR titles carry it                                                                                                      |
| Spec code            | `UC-` use case, `FR-` functional requirement, `BR-` business rule, `NFR-` non-functional requirement, `AD-` architecture decision. For developers; never shown to users |
| `needs-decision`     | A label for an issue where specs disagree. Work stops until someone decides                                                                                             |
| Contract issue       | The issue for a change to `contracts/`. It lands before the feature that needs it                                                                                       |
| Infra issue          | The issue for a change to a shared infrastructure file such as a migration, `router.go` or a compose file                                                               |
| Hotspot              | A shared file or folder that many changes touch: `contracts/`, `backend/migrations/`, `router.go`, `deploy/`, `.github/workflows/`. A hotspot PR needs a human to merge |
| Owned paths          | The paths one issue may change. Everything else needs another issue                                                                                                     |
| Required check       | A CI check that must pass before a merge: `ci-ok`, `commitlint`, `pr-title`, `e2e`, `e2e-mock` and `zap`                                                                |
| `ci-ok`              | One check that passes when every area job (backend, web, contracts, codegen, deploy) passed or was skipped                                                              |
| Conventional Commits | The commit message format `type(scope): summary`, checked by commitlint                                                                                                 |
| Squash merge         | The only merge style. All commits of a PR become one commit on `main`                                                                                                   |
| Runbook              | A step-by-step page for an operation, in [`docs/runbooks/`](runbooks/dev.md)                                                                                            |
