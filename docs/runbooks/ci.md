# CI runbook: checks, merge and release

What runs when you open a pull request, which checks must pass, and what to do when one fails.
Production deploys are in [deploy.md](deploy.md). Running things on your machine is in [dev.md](dev.md).
Branch, commit and PR rules are in [CONTRIBUTING.md](../../CONTRIBUTING.md).

Files: [`ci.yml`](../../.github/workflows/ci.yml), [`ci-e2e.yml`](../../.github/workflows/ci-e2e.yml), [`pr-lint.yml`](../../.github/workflows/pr-lint.yml), [`release.yml`](../../.github/workflows/release.yml), [`specs-pdf.yml`](../../.github/workflows/specs-pdf.yml).

## Start here

| I want to                                 | Go to                                     |
| ----------------------------------------- | ----------------------------------------- |
| See the whole path from PR to production  | [The big picture](#the-big-picture)       |
| Know what each workflow and job does      | [Workflows and jobs](#workflows-and-jobs) |
| Understand why a check shows "skipped"    | [Required checks](#required-checks)       |
| Run e2e on a branch where it was skipped  | [Run e2e by hand](#run-e2e-by-hand)       |
| Know who may merge what                   | [Merge rules](#merge-rules)               |
| See what a release does                   | [Release pipeline](#release-pipeline)     |
| Fix a red check                           | [When CI fails](#when-ci-fails)           |
| Run a CI job on my machine                | [Run it locally](#run-it-locally)         |
| Look up durations, artifacts and triggers | [Reference](#reference)                   |

## The big picture

```mermaid
flowchart TD
    pr(["PR opened or pushed"]) --> ci["ci.yml"]
    pr --> e2ew["ci-e2e.yml"]
    pr --> lint["pr-lint.yml"]
    pr -. "only for .tex and figures" .-> spdf["specs-pdf.yml"]

    ci --> ch1["changes<br/>path filter"]
    ch1 --> area["backend, web, contracts,<br/>codegen, deploy<br/>(each only if its paths changed)"]
    area --> ok["ci-ok<br/>always runs"]

    e2ew --> ch2["changes<br/>path filter"]
    ch2 --> e2e["e2e-mock, e2e, zap<br/>(each only if its paths changed)"]

    lint --> pt["pr-title"]
    lint --> cl["commitlint"]

    ok --> req{"Six required checks green?<br/>ci-ok, commitlint, pr-title,<br/>e2e, e2e-mock, zap"}
    e2e --> req
    pt --> req
    cl --> req
    req -- "no" --> fix["Fix, push again"]
    fix --> pr
    req -- "yes" --> rev["1 approving review<br/>and branch up to date"]
    rev --> merge["Squash merge to main"]
    merge --> rel["release.yml on main<br/>images tagged by SHA, SBOM"]
    merge --> ci2["ci.yml on main"]
    rel --> stg["Staging deploys by SHA"]
    stg --> tag["Push tag vX.Y.Z"]
    tag --> rel2["release.yml on the tag<br/>adds version tag, GitHub release"]
    rel2 --> dep(["Deploy a version<br/>see deploy.md"])
```

- Every workflow starts on the PR. Skipped jobs count as passed (see [Required checks](#required-checks)).
- `govulncheck` and a full run of `e2e-mock`, `e2e` and `zap` also run every night on `main`.
- Deploying is manual: [Cut a release](deploy.md#cut-a-release) and [Deploy a version](deploy.md#deploy-a-version).

## Workflows and jobs

Typical times come from real runs on 30 Nov 2026 (see [Reference](#reference)). They vary by a few minutes.

### ci.yml

Runs on every pull request and on every push to `main`. A newer push cancels the older run of the same PR.

The `changes` job reads the changed paths. Each area job runs only when its paths changed. `ci-ok` waits for all of them.

```mermaid
flowchart LR
    ch["changes<br/>6 s"] --> b["backend<br/>5 min"]
    ch --> w["web<br/>1.7 min"]
    ch --> c["contracts<br/>15 s"]
    ch --> g["codegen<br/>1.7 min"]
    ch --> d["deploy<br/>50 s"]
    b --> ok["ci-ok"]
    w --> ok
    c --> ok
    g --> ok
    d --> ok
```

| Job         | Runs when                                                                    | What it runs                                                                                                |
| ----------- | ---------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `changes`   | Always                                                                       | `dorny/paths-filter`, outputs one flag per area                                                             |
| `backend`   | `backend/**`, `contracts/**`, `Makefile`, `ci.yml`                           | gofumpt, golangci-lint (with gosec), govulncheck, `go test ./...` with Postgres 19 and Valkey 8 as services |
| `web`       | `web/**`, `contracts/**`, `Makefile`, root package files, `.nvmrc`, `ci.yml` | ESLint, Prettier, typecheck, Vitest, `next build`                                                           |
| `contracts` | `contracts/**`, `ci.yml`                                                     | Spectral lint of every OpenAPI root document (`--fail-severity=error`)                                      |
| `codegen`   | Any `backend` or `web` trigger                                               | `make gen`, then fails if `git status --porcelain` shows anything                                           |
| `deploy`    | `deploy/**`, `ci.yml`                                                        | shellcheck on every `deploy/**/*.sh`, then 13 shell test scripts (no Docker needed, they stub it)           |
| `ci-ok`     | Always, even when others fail                                                | Fails if any needed job failed or was cancelled. Skipped counts as passed                                   |

Docs-only PRs trigger no area job, so `ci-ok` passes in seconds.

### ci-e2e.yml

Runs on every pull request, every night at 20:00 UTC (03:00 Bangkok), and on demand.

| Job           | Runs when                                                                                                                | What it runs                                                                                        | Time    |
| ------------- | ------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------- | ------- |
| `changes`     | Always on a PR                                                                                                           | Path filter: `mock`, `stack`, `zap`                                                                 | 6 s     |
| `e2e-mock`    | Nightly, on demand, or a PR touching `backend/**`, `web/**`, `e2e/**`, `contracts/**`, `ci-e2e.yml`                      | e2e typecheck, then Playwright in mock mode, with the axe gate (every page at 375 and 1280 px)      | 15 min  |
| `e2e`         | Nightly, on demand, or a PR touching `backend/**`, `web/**`, `contracts/**`, `e2e/**`, `deploy/compose/**`, `ci-e2e.yml` | Starts the compose stack, runs Playwright against the real api                                      | 4.5 min |
| `zap`         | Nightly, on demand, or a PR touching `e2e/zap/**`, `deploy/compose/**`, `web/src/proxy.ts`, api middleware, `ci-e2e.yml` | OWASP ZAP baseline (public and signed-in pages) and api scan. Passive only. Fails on medium or high | 8 min   |
| `govulncheck` | Nightly and on demand only                                                                                               | `govulncheck ./...`. PRs get the same scan inside `backend` in ci.yml                               | 30 s    |

A new push cancels the older run of the same ref. The axe gate in `e2e-mock` fails the job on any new WCAG 2.2 AA violation.

Only a docs-only PR (or one that touches nothing in these lists, such as `loadtest/**`) skips `e2e` and `e2e-mock`. A backend-only or web-only PR runs both. `zap` still has narrow paths, so it can skip on a code PR: see [Run e2e by hand](#run-e2e-by-hand).

### pr-lint.yml

Runs on a PR when it is opened, edited, pushed, reopened or marked ready. Editing the title reruns it.

| Job          | What it checks                                                                                                                                 | Time |
| ------------ | ---------------------------------------------------------------------------------------------------------------------------------------------- | ---- |
| `pr-title`   | Title matches `type(scope): subject (IO-n)`: lowercase start, 3 to 68 more characters before the key. Dependabot titles skip the `(IO-n)` part | 3 s  |
| `commitlint` | Every commit from the PR base to its head passes [`commitlint.config.js`](../../commitlint.config.js)                                          | 24 s |

### release.yml

Runs on a push to `main`, on a push of a tag `v*.*.*`, and by hand. See [Release pipeline](#release-pipeline).

### specs-pdf.yml

Runs on a PR that changes `docs/specs/**/*.tex`, `docs/specs/**/figures/**` or the workflow, and by hand. It builds the two LaTeX specs to PDF with XeLaTeX (about 1 min) and fails on a missing Thai character. It is not a required check. Download the `specs-pdf` artifact and commit the PDFs, as [docs/specs/README.md](../specs/README.md) says.

## Required checks

Branch protection on `main` requires six checks. The full table is in [CONTRIBUTING.md](../../CONTRIBUTING.md#required-checks).

| Check        | Workflow      |
| ------------ | ------------- |
| `ci-ok`      | `ci.yml`      |
| `commitlint` | `pr-lint.yml` |
| `pr-title`   | `pr-lint.yml` |
| `e2e`        | `ci-e2e.yml`  |
| `e2e-mock`   | `ci-e2e.yml`  |
| `zap`        | `ci-e2e.yml`  |

Why a skipped check counts as passed:

- Filtering is done per job (`if:` on each job), not with `paths:` on the workflow. The workflow always starts, so every required name always reports.
- GitHub treats a skipped job as success. A workflow that never started would leave its required check Pending forever.
- `ci-ok` is the one required name for the five area jobs, so a new area job needs no change to branch protection.
- `ci-ok` cannot wait for `ci-e2e.yml` (another workflow), so the three e2e jobs are required by name.

### Run e2e by hand

`e2e` and `e2e-mock` run for any change to `backend/**`, `web/**`, `contracts/**` and `e2e/**`, so most code PRs run them by themselves. They skip for a PR that touches none of those, such as one that only changes `deploy/backup/**`, `loadtest/**` or the root files. `zap` has narrow paths (`e2e/zap/**`, `deploy/compose/**`, `web/src/proxy.ts`, `backend/internal/http/middleware/**`), so it skips on most code PRs. Skipped checks still show green.

Rule: before you merge a PR that is not docs-only, `e2e` and `e2e-mock` must have run on the head commit. If the PR shows them as skipped, run them yourself.

```sh
gh workflow run ci-e2e.yml --ref <branch>
gh run list --workflow ci-e2e.yml --branch <branch> --limit 3
gh run watch <run-id>
```

Check: the `workflow_dispatch` run on your head SHA shows `e2e`, `e2e-mock`, `zap` and `govulncheck` green. Push again and you must run it again, because the result belongs to the old head.

## Merge rules

Short version. The full rules are in [CONTRIBUTING.md](../../CONTRIBUTING.md#merge-rules).

- Six required checks green, and the branch up to date with `main` (strict).
- One approving review. Repository admins are not forced to have it.
- Squash merge only. The squash message is the PR title.
- A human merges hotspot PRs: label `hotspot` or `needs-decision`, or a change to `contracts/`, `backend/migrations/`, `backend/internal/http/router.go`, `deploy/` or `.github/workflows/`.
- A reviewer agent that did not write the code merges the rest when CI is green and its verdict is APPROVE.

## Release pipeline

`release.yml` has two kinds of run for one commit. The first, on `main`, builds the images. The second, on the version tag, adds the version name and publishes. One concurrency group per SHA keeps them in order, so the tag run finds the image and does not build a second digest.

```mermaid
sequenceDiagram
    autonumber
    actor P as Person
    participant GH as GitHub
    participant R as release.yml
    participant G as GHCR
    P->>GH: squash merge to main
    GH->>R: push to main
    R->>R: meta: version empty, push=true
    par one job per image
        R->>G: build cre-api, cre-worker, cre-migrate, cre-web
        Note right of G: tag = full commit SHA
    and
        R->>R: sbom: CycloneDX of Go modules and pnpm lockfile
    end
    Note over P,G: Staging deploys by SHA and passes
    P->>GH: push tag v1.4.0
    GH->>R: push of the tag
    R->>R: meta: tag commit must be on main, tag must be SemVer
    R->>G: image of that SHA exists? retag, no rebuild
    R->>G: check SHA and version tags share one digest
    R->>R: sbom again
    R->>GH: github-release: notes since last tag, SBOM attached
```

- Images: `ghcr.io/<owner>/<repo>/cre-api`, `cre-worker`, `cre-migrate`, `cre-web`.
- A tag with a dash (`v1.4.0-rc.1`) makes a pre-release.
- If no SHA image exists yet, the tag run builds once and pushes both tags.
- The SBOM is a workflow artifact on every run and a release asset on a tag run. It fails if it lists no Go or npm component.
- Rehearse with no push: `gh workflow run release.yml --ref main -f dry_run=true -f version=v0.0.0-dryrun`.
- Steps for a person: [Cut a release](deploy.md#cut-a-release).

## When CI fails

| Symptom                                                        | Where to look                                                                                      | Fix                                                                                                                                                                                                                  |
| -------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `commitlint` red                                               | Job log: the rule name and the bad commit                                                          | Header over 72 characters, scope not in the list in CONTRIBUTING, uppercase subject, or a missing type. Reword with a rebase, push with `--force-with-lease`. Check first: `pnpm exec commitlint --from origin/main` |
| `pr-title` red                                                 | Job log prints the regex and your title                                                            | Use `type(scope): subject (IO-n)`, lowercase start. Edit the title, the check reruns                                                                                                                                 |
| `codegen` red: "Generated code is stale"                       | Job log lists the changed files                                                                    | Run `make gen`, commit the result                                                                                                                                                                                    |
| `backend` red at gofumpt                                       | Job log lists the files                                                                            | Run `gofumpt -w` on them (CI uses v0.12.0)                                                                                                                                                                           |
| `backend` red at golangci-lint or gosec                        | Job log, file and line                                                                             | Fix it. A real false positive: `//nolint:gosec // <reason>`                                                                                                                                                          |
| `backend` red at govulncheck                                   | Job log names the module and the fixed version                                                     | `go get <module>@<fixed>`, `go mod tidy`, say so in the PR                                                                                                                                                           |
| `backend` red at `go test`                                     | Job log                                                                                            | Run `cd backend && go test ./...` locally (needs Docker for testcontainers)                                                                                                                                          |
| `web` red                                                      | The failing step name: ESLint, Prettier, Typecheck, Vitest, Build                                  | Run the same command with `pnpm --dir web ...`. Prettier: `pnpm --dir web exec prettier --write .`                                                                                                                   |
| `contracts` red                                                | Spectral output, rule and path                                                                     | Fix the OpenAPI file. Only errors fail                                                                                                                                                                               |
| `deploy` red at shellcheck                                     | Job log, file, line and `SCxxxx` code                                                              | Fix the script, or add a directive with a reason. Run `shellcheck -x` locally                                                                                                                                        |
| `deploy` red at a shell test                                   | Job log, the test script that exited non-zero                                                      | Run that script with `sh` (`bash` for `init_env_test.sh`) from the repo root                                                                                                                                         |
| `e2e` or `e2e-mock` red                                        | Artifact `playwright` or `playwright-mock` (report, traces), and the "Compose logs" step for `e2e` | Open the trace: `pnpm --dir e2e exec playwright show-trace <zip>`. Rerun the failed job once to tell a flake from a bug. Fix the cause, never skip the test                                                          |
| `e2e-mock` red on an axe test                                  | Job log lists the rule, page and width                                                             | Fix the markup or contrast. Do not loosen the gate                                                                                                                                                                   |
| `zap` red                                                      | Artifact `zap-report` (HTML per scan), linked in the job summary                                   | A medium or high alert. Fix the header or the code. A justified exception goes in `e2e/zap/rules.tsv` with a reason                                                                                                  |
| A required check stays "Expected, waiting for status"          | The PR checks list: is the workflow listed at all?                                                 | The workflow did not start (a draft does not stop it, a merge conflict does). Resolve the conflict, push. Skipped is fine, it is not waiting                                                                         |
| A check is green but shows "skipped" and you changed that area | The `changes` job log                                                                              | The filter did not match your paths. [Run e2e by hand](#run-e2e-by-hand)                                                                                                                                             |
| "This branch is out-of-date with the base branch"              | PR page                                                                                            | `git fetch origin && git rebase origin/main && git push --force-with-lease`. Never merge main into the branch                                                                                                        |
| A run was "cancelled"                                          | Newer push on the same ref                                                                         | Normal. Look at the newest run                                                                                                                                                                                       |
| `release` meta fails: "is not on main"                         | Tag run log                                                                                        | You tagged a commit that is not on `main`. Never move a pushed tag: cut a new version on a commit on `main`                                                                                                          |
| `release` fails: "is not a SemVer tag"                         | Tag run log                                                                                        | Tag as `v1.4.0` or `v1.4.0-rc.1`                                                                                                                                                                                     |

## Run it locally

| CI job                 | Command (from the repo root)                                                                                              | Needs                                            |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------ |
| `codegen`              | `make gen`, then `git status` must be clean                                                                               | Node, Go                                         |
| `backend` (lint)       | `make lint` (golangci-lint if installed, `go vet` if not; govulncheck; Spectral; web ESLint)                              | Network the first time                           |
| `backend` (gofumpt)    | `cd backend && gofumpt -l .` (not part of `make lint`)                                                                    | gofumpt v0.12.0                                  |
| `backend` (test)       | `make test-backend`                                                                                                       | Docker (testcontainers)                          |
| `web`                  | `pnpm --dir web lint`, `format:check`, `typecheck`, `test`, `build`                                                       | Node 24.22.3, pnpm                               |
| `contracts`            | `make lint` runs Spectral on the bundled contract                                                                         | Node                                             |
| `deploy` (shellcheck)  | `find deploy -name '*.sh' -print0 \| xargs -0 shellcheck -x`                                                              | shellcheck                                       |
| `deploy` (shell tests) | `sh deploy/test/<name>_test.sh` for each file in `deploy/test/` and `deploy/backup/test/` (`bash` for `init_env_test.sh`) | Docker helps `caddyfile_test` and `compose_test` |
| Docker version check   | `sh deploy/check-docker.sh`                                                                                               | Docker                                           |
| `e2e`                  | `pnpm --dir e2e run stack:up`, then `pnpm --dir e2e test`, then `stack:down`                                              | Docker, ports 80 and 443                         |
| `e2e-mock`             | `pnpm --dir e2e typecheck`, then `pnpm --dir e2e run test:mock`                                                           | Playwright Chromium                              |
| `zap`                  | With the e2e stack up: `pnpm --dir e2e run zap`                                                                           | Docker, `python3`                                |
| `commitlint`           | `pnpm exec commitlint --from origin/main`                                                                                 | Node                                             |
| `pr-title`             | Compare your title with the regex in [CONTRIBUTING.md](../../CONTRIBUTING.md#pull-requests)                               |                                                  |

Everything before a push: `make gen lint test`. Steps and checks for each e2e way are in [dev.md](dev.md#d-end-to-end-tests).

## Reference

### Durations

Measured on 30 Nov 2026, GitHub-hosted `ubuntu-latest`, from `gh run view --json jobs`.

| Job                      | Seconds  | Source                                |
| ------------------------ | -------- | ------------------------------------- |
| `ci` `backend`           | 299-313  | a PR run and a `main` run             |
| `ci` `web`               | 99-105   | same                                  |
| `ci` `codegen`           | 94-110   | same                                  |
| `ci` `deploy`            | 44-49    | same                                  |
| `ci` `contracts`         | 13-16    | same                                  |
| `ci-e2e` `e2e-mock`      | 888-1030 | two dispatch runs and the nightly run |
| `ci-e2e` `e2e`           | 245-279  | same                                  |
| `ci-e2e` `zap`           | 467-480  | same                                  |
| `ci-e2e` `govulncheck`   | 26-37    | same                                  |
| `pr-lint` `commitlint`   | 24       | a PR run                              |
| `release` images on main | 20-102   | two main runs (build cache helps)     |
| `release` images on tag  | 40-80    | the `v0.1.5` run (retag or build)     |
| `release` `sbom`         | 26-35    | same                                  |
| `specs-pdf` `build`      | 60       | a PR run                              |

A PR that touches `backend/**` or `web/**` is ready in about 15 to 17 minutes: `ci` takes about 5 minutes, and `e2e-mock` (the slowest, about 15 minutes) and `e2e` run in parallel with it. A docs-only PR is ready in seconds.

### Artifacts and limits

| Artifact            | Workflow and job    | Kept                                              | Holds                             |
| ------------------- | ------------------- | ------------------------------------------------- | --------------------------------- |
| `playwright`        | `ci-e2e` `e2e`      | 14 days, always                                   | HTML report, traces, videos       |
| `playwright-mock`   | `ci-e2e` `e2e-mock` | 14 days, on failure                               | HTML report, traces               |
| `zap-report`        | `ci-e2e` `zap`      | 14 days, always                                   | One HTML and JSON report per scan |
| `cre-sbom.cdx.json` | `release` `sbom`    | Workflow default, and the GitHub release on a tag | CycloneDX SBOM                    |
| `specs-pdf`         | `specs-pdf` `build` | 14 days                                           | The two spec PDFs                 |
| `specs-pdf-logs`    | `specs-pdf` `build` | 14 days, always                                   | LaTeX logs                        |

Job time limits: `e2e-mock` 25 min, `e2e` and `zap` 40 min, `govulncheck` 10 min, `specs-pdf` 20 min.

### Permissions

All workflows default to read-only `contents`. `release.yml` adds `packages: write`, and only the `github-release` job gets `contents: write`. Every action is pinned by full commit SHA, with the version in a comment (for example `actions/checkout@11d5960… # v4.4.0`). Dependabot security PRs update the pins.
