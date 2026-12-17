# Contributing

Branch, commit and PR rules. For how the system works see [architecture.md](docs/architecture.md); to add a feature step by step see [the guide](docs/guides/add-a-feature.md); every doc is listed in [docs/README.md](docs/README.md).

## Branches

- Name: `<type>/IO-<n>-<short-kebab-slug>`, lowercase, at most 50 characters.
- Types: `feat`, `fix`, `chore`, `test`, `docs`, `ci`, `build`, `spike` (a spike is never merged as code).
- Branch from the latest `main`. One issue per branch.
- Rebase on main (`git pull --rebase origin main`). Never merge main into a branch.
- Delete the branch after merge.

## Commits

Conventional Commits 1.0, enforced by commitlint.

```
<type>(<scope>): <summary>

<body: why, not how; wrap at 72>

Refs: IO-<n>
```

- Types: `feat`, `fix`, `refactor`, `perf`, `test`, `docs`, `build`, `ci`, `chore`, `revert`.
- Scopes (fixed list): `api`, `worker`, `migrate`, `engine`, `db`, `auth`, `account`, `catalogue`, `projects`, `versions`, `assessments`, `results`, `dashboard`, `reports`, `jobs`, `admin`, `audit`, `export`, `web`, `ui`, `i18n`, `contracts`, `deploy`, `ci`, `e2e`, `repo`.
- Summary: imperative, lowercase, no period. Header at most 72 characters.
- One logical change per commit. Each commit compiles and passes tests.
- Breaking change: `!` after the scope and a `BREAKING CHANGE:` footer.

Example:

```
feat(engine): score RL for a–c only indicators

EC-HS-2 and EC-HS-5 have no d and e thresholds. Pick the branch
from the NULL pattern and reject any other pattern.

Refs: IO-23
```

## Commit identity

GitHub must show which teammate is responsible for each commit and PR, not a generic agent name.

- An agent commits as its human owner: set `git config user.name` and `git config user.email` in the clone to the owner's name and an email verified on the owner's GitHub account.
- An agent pushes and opens PRs with its owner's GitHub credentials, so the PR and the squash commit on `main` carry the owner's name.
- Optional: add a `Co-Authored-By: <agent name> <email>` trailer after `Refs: IO-<n>` to show the agent's part. It adds a co-author; it never replaces the owner.

## Pull requests

- Title = squash commit header + issue key: `<type>(<scope>): <summary> (IO-<n>)`. A PR comes from a Linear issue (`IO-<n>`) or, when Linear is not available, a GitHub issue (`#<n>`).
- The title must match:
  `^(feat|fix|refactor|perf|test|docs|build|ci|chore|revert)\([a-z0-9-]+\)!?: [a-z].{3,68} \((IO-\d+|#\d+)\)$`
- Examples: `feat(projects): add soft delete with version cascade (IO-40)`, `fix(reports): render the report again when its file is missing (#373)`.
- From a GitHub issue use `gh-<n>` in the branch (`fix/gh-373-reports-rebuild-missing-file`), `Refs: #<n>` in commits and `Closes #<n>` in the PR body.
- Body: use the pull request template.
- Open a draft PR after the first commit.

## Required checks

How the pipeline fits together, with diagrams, durations and what to do when a check fails: [CI runbook](docs/runbooks/ci.md).

Require exactly these six status checks on `main` (the branch protection of `main` lists the same six). Branch protection also requires one approving review (see [Merge rules](#merge-rules)):

| Check        | Workflow      | What it does                                                                                                                                                                                                                                                                       |
| ------------ | ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ci-ok`      | `ci.yml`      | Always runs. Fails if any area job failed or was cancelled; passes when jobs were skipped by the path filter                                                                                                                                                                       |
| `pr-title`   | `pr-lint.yml` | Title matches the PR title regex above                                                                                                                                                                                                                                             |
| `commitlint` | `pr-lint.yml` | commitlint on every commit in the PR                                                                                                                                                                                                                                               |
| `e2e-mock`   | `ci-e2e.yml`  | Playwright in mock mode with the axe gate. Runs when `backend/**`, `web/**`, `e2e/**`, `contracts/**` or the workflow changed; skipped otherwise, which counts as passed                                                                                                           |
| `e2e`        | `ci-e2e.yml`  | Playwright against the full compose stack. Runs when `backend/**`, `web/**`, `contracts/**`, `e2e/**`, `deploy/compose/**` or the workflow changed; skipped otherwise, which counts as passed                                                                                      |
| `zap`        | `ci-e2e.yml`  | OWASP ZAP passive scans against the full compose stack; fails on a medium or high alert. Runs when `deploy/compose/**` (the compose files and Caddyfiles), `web/src/proxy.ts`, the api middleware, `e2e/zap/**` or the workflow changed; skipped otherwise, which counts as passed |

The `govulncheck` job in `ci-e2e.yml` is not a required check: it is the nightly scan, and pull requests get the same scan from the required `backend` job. `zap` also runs nightly.

Path filtering is done per job inside `ci.yml` and `ci-e2e.yml` (job `changes`, using `dorny/paths-filter`), never with workflow-level `paths:`, so these six names always report. Do not list the area jobs as required: `ci-ok` already covers them, so a new area job needs no change to branch protection. A job skipped by its filter reports as skipped, which counts as passed.

Area jobs behind `ci-ok`:

| Job         | Runs when                                                          | What it does                                                                                                                         |
| ----------- | ------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| `backend`   | `backend/**`, `contracts/**`, `Makefile`                           | gofumpt, golangci-lint, `go test ./...` with Postgres and Valkey                                                                     |
| `web`       | `web/**`, `contracts/**`, `Makefile`, root package files, `.nvmrc` | ESLint, Prettier, typecheck, Vitest, build                                                                                           |
| `contracts` | `contracts/**`                                                     | Spectral lint of the OpenAPI files                                                                                                   |
| `codegen`   | any backend or web trigger                                         | `make gen`, then fails if `git status --porcelain` is not empty (stale or untracked generated code)                                  |
| `deploy`    | `deploy/**`                                                        | shellcheck on every `deploy/**/*.sh`, then the deploy shell tests (preflight, deploy, init-env, Caddyfile headers, compose networks) |

How to run `e2e` by hand when the path filter skipped it: [CI runbook](docs/runbooks/ci.md#run-e2e-by-hand).

Toolchain versions come from the repo: `backend/go.mod`, `.nvmrc` and `packageManager` in `package.json`.

## Dependabot PRs

- Dependabot opens PRs only for security fixes, of any size (patch, minor or major, as the fix requires). There are no weekly version updates and no routine bumps: if it works, it works. `open-pull-requests-limit: 0` turns version updates off; security updates keep their own cap.
- Covered: Go, npm and GitHub Actions, one grouped security PR per ecosystem. Docker base images are not covered by Dependabot security updates, so they are not configured.
- Titles look like `chore(web): bump the npm group across 1 directory with 2 updates`. The `pr-title` check accepts them without an issue key; type, scope and lowercase are still checked. Human PRs always need `(IO-n)` or `(#n)`.
- Review: a reviewer agent or a human checks that CI is green and reads the changelog and breaking changes of the fix, especially majors, because the stack is fixed (AGENTS.md). If a major cannot be taken, close the PR and open an issue for a manual fix. Do not add `ignore` rules to `.github/dependabot.yml`: they also block security fixes.
- Merge: squash merge when CI is green. Changes to `.github/dependabot.yml` or `.github/workflows/` are hotspots and need a human.

## Merge rules

- CI green and PR title check passing.
- One approving review. Branch protection on `main` enforces it for everyone except repository admins: a PR without an approval cannot merge. The repository owner (Tae) is the only admin and may merge without a GitHub approval, but still only after green required checks and an APPROVE verdict from a reviewer who did not write the code. Who reviews depends on what the PR touches:
  - **Most PRs:** a reviewer agent that did not write the code. It runs the review checklist in the Linear agent guide, posts its verdict as a PR comment, and squash-merges when CI is green and the verdict is APPROVE.
  - **Human review required (Tae):** PRs labelled `hotspot` or `needs-decision`, and any PR that changes `contracts/`, `backend/migrations/`, `backend/internal/http/router.go`, `deploy/` or `.github/workflows/`. A reviewer agent may still review these, but only a human merges them.
- Branch up to date with main.
- Squash merge only. The squash message is the PR title plus the What bullets.
- Target at most 400 changed lines, excluding generated code.

## Linear

- Issues live in the Linear team printf() scanf() (key `IO`), project "Construction Risk Expert v1".
- A branch name containing `IO-<n>` and `Closes IO-<n>` in the PR body link the PR to the issue.
- Issue title = PR title without the key.
