# Guide: add a feature end to end

How to ship one change that touches the contract, the database, the Go api and the web app, with tests at every layer.
The worked example is `GET /jobs/{id}`, the endpoint the web app polls while a PDF report is built. It is small and has every layer.
How the pieces fit is in [architecture.md](../architecture.md#code-layout). Rules for agents are in [AGENTS.md](../../AGENTS.md); branches, commits and PRs are in [CONTRIBUTING.md](../../CONTRIBUTING.md).

## Start here

| I want to                         | Go to                                                        |
| --------------------------------- | ------------------------------------------------------------ |
| Know what I may change in one PR  | [Before you start](#before-you-start)                        |
| See the order of the work         | [The path](#the-path)                                        |
| Change the API shape              | [1. Contract](#1-contract)                                   |
| Write SQL                         | [3. Query](#3-query)                                         |
| Write the business rule           | [4. Service](#4-service)                                     |
| Add the HTTP route                | [5. Handler](#5-handler)                                     |
| Build the screen                  | [6. Web](#6-web)                                             |
| Test the whole thing in a browser | [7. End-to-end tests](#7-end-to-end-tests)                   |
| Open the PR                       | [8. Check, commit, open the PR](#8-check-commit-open-the-pr) |
| Fix a stale-code or failing check | [Troubleshooting](#troubleshooting)                          |

## Before you start

One issue, one branch, one PR. Work only in the paths the issue owns.

- A **feature** owns its own `handler/<domain>`, `service/<domain>`, `dal/queries/<domain>.sql`, `web/src/features/<feature>`, `web/messages/th/<feature>.json`, its route-group pages and its tests.
- Some paths are **shared**. Never change them from a feature branch: `contracts/`, `backend/migrations/`, `backend/internal/http/router.go` and `deploy/compose/compose.yaml`. If you need a contract field, a column or a new domain route, stop and ask for a `contract` or `infra` issue. That change lands first, in its own PR.
- Read only the spec parts the issue names ([specs](../specs/README.md)). If specs disagree, stop and label the issue `needs-decision`.
- Branch from the latest `main`: `git checkout main && git pull --rebase`, then create the branch named in the issue.

Check: `git status` is clean and `make gen` changes nothing on a fresh branch.

## The path

```mermaid
flowchart LR
    c["1. Contract<br/>OpenAPI"] --> g1["2. make gen"]
    g1 --> q["3. Query<br/>SQL"]
    q --> g2["make gen"]
    g2 --> s["4. Service"]
    s --> h["5. Handler"]
    h --> w["6. Web<br/>query, mock, Thai text"]
    w --> e["7. e2e"]
    e --> pr["8. Commit and PR"]
```

Write the test before the code in every step. It fails first, then passes.

| Layer          | Worked example (`GET /jobs/{id}`)                                                                                                                             |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Contract       | [`paths/jobs.yaml`](../../contracts/openapi/paths/jobs.yaml), [`schemas/jobs.yaml`](../../contracts/openapi/schemas/jobs.yaml)                                |
| Query          | [`dal/queries/jobs.sql`](../../backend/internal/dal/queries/jobs.sql), query `GetJobForRequester`                                                             |
| Service        | [`service/jobs/jobs.go`](../../backend/internal/service/jobs/jobs.go), `GetForRequester`                                                                      |
| Service test   | [`jobs_integration_test.go`](../../backend/internal/service/jobs/jobs_integration_test.go)                                                                    |
| Handler        | [`handler/jobs/jobs.go`](../../backend/internal/http/handler/jobs/jobs.go) and [`routes.go`](../../backend/internal/http/handler/jobs/routes.go)              |
| Handler test   | [`jobs_test.go`](../../backend/internal/http/handler/jobs/jobs_test.go) (includes the contract check)                                                         |
| Route security | [`securitytest/coverage_test.go`](../../backend/internal/securitytest/coverage_test.go), row `GET /jobs/{}`                                                   |
| Web query      | [`features/reports/api.ts`](../../web/src/features/reports/api.ts), `fetchJob`                                                                                |
| Web mock       | [`web/src/mocks/jobs.ts`](../../web/src/mocks/jobs.ts), registered in [`handlers.ts`](../../web/src/mocks/handlers.ts)                                        |
| Thai text      | [`messages/th/reports.json`](../../web/messages/th/reports.json)                                                                                              |
| Web tests      | [`mocks/jobs.test.ts`](../../web/src/mocks/jobs.test.ts), [`features/reports/reports.test.tsx`](../../web/src/features/reports/reports.test.tsx)              |
| e2e            | [`e2e/mock/report.spec.ts`](../../e2e/mock/report.spec.ts) (mock mode) and [`report-flow.spec.ts`](../../e2e/tests/assessment/report-flow.spec.ts) (real api) |

## 1. Contract

The OpenAPI files are the single source of the API shape. Add the endpoint to `contracts/openapi/paths/<domain>.yaml` and its types to `schemas/<domain>.yaml`. The root [`openapi.yaml`](../../contracts/openapi/openapi.yaml) lists neither; `contracts/bundle.mjs` merges them.

In the example, `getJob` takes a path `id`, answers `200` with a `Job` and lists the shared error responses.

```yaml
/jobs/{id}:
  get:
    operationId: getJob
    summary: Get the status of a job
    responses:
      "200":
        description: The job.
        content:
          application/json:
            schema:
              $ref: ../schemas/jobs.yaml#/Job
      "401":
        $ref: ../schemas/common.yaml#/responses/Unauthorized
      "404":
        $ref: ../schemas/common.yaml#/responses/NotFound
```

Rules that Spectral enforces ([`.spectral.yaml`](../../contracts/.spectral.yaml)):

- Every operation has an `operationId`.
- Path segments are kebab-case; `{param}` names are snake_case.
- Every 4xx response uses the shared error envelope (`responses/*` in `schemas/common.yaml`).
- JSON fields are snake_case. Error `code` values are stable machine codes; never put user-facing prose in `message`.

Say in the description who may call it and what a stranger gets (here: the requester only, everyone else 404).

This step is its own `contract` issue and PR. Conventions for clients are in [api.md](api.md).

Check: `make lint` passes the Spectral step.

## 2. Generate

```sh
make gen
```

It bundles the contract, then generates the Go types, the sqlc code, the TypeScript types and the MSW worker. Generated code is committed.

| Output                                  | From                                          |
| --------------------------------------- | --------------------------------------------- |
| `backend/internal/http/api/api.gen.go`  | the bundled OpenAPI                           |
| `backend/internal/dal/sqlc/`            | `backend/migrations/` and `dal/queries/*.sql` |
| `web/src/lib/api/generated/schema.d.ts` | the bundled OpenAPI                           |
| `web/public/mockServiceWorker.js`       | the MSW package                               |

Check: `git status` lists only the generated files you expect. CI runs `make gen` and fails if anything is left over.

## 3. Query

A new table or column is a migration: timestamped up and down files in `backend/migrations/`, in an `infra` issue. sqlc reads the migrations, so a new one needs no config change.

Put hand-written SQL in `backend/internal/dal/queries/<domain>.sql`. One `-- name:` comment names each query and says how many rows it returns (`:one`, `:many`, `:exec`, `:execrows`).

The example puts the ownership rule in the query, so another account's job looks absent:

```sql
-- name: GetJobForRequester :one
-- The owner check lives in the query: another account's job looks absent.
SELECT * FROM job WHERE id = @id AND requested_by = @requested_by;
```

Rules:

- Any query for a user's data filters by the owner. An admin path never reads another user's projects.
- Never recalculate on read. Read what was stored on submit.
- Prefer named parameters (`@name`), as in `jobs.sql`.

Run `make gen`. Check: the new method exists on `sqlc.Queries` in `backend/internal/dal/sqlc/`.

## 4. Service

The service holds the business rule and the transaction. It is a Go package in `backend/internal/service/<domain>` that takes a `dal.DBTX` (or a `dal.Beginner` for a transaction) and returns plain Go types and sentinel errors.

Write the test first. Services get unit tests, and anything that touches SQL gets an integration test that starts a real PostgreSQL with testcontainers ([`testutil`](../../backend/internal/testutil) gives fixtures such as `NewOwnerDB`, `NewAccount` and `NewProject`). Docker must be running.

```go
func (s *Service) GetForRequester(ctx context.Context, id, requester uuid.UUID) (Job, error) {
	r, err := sqlc.New(s.db).GetJobForRequester(ctx, sqlc.GetJobForRequesterParams{ID: id, RequestedBy: requester})
	if errors.Is(err, pgx.ErrNoRows) {
		return Job{}, ErrNotFound
	}
	if err != nil {
		return Job{}, fmt.Errorf("jobs: get: %w", err)
	}
	return fromRow(r), nil
}
```

Rules:

- Map "no rows" to a sentinel such as `ErrNotFound`. The handler turns it into 404.
- Wrap other errors with context, as above, and return them.
- Scoring belongs in [`engine`](../../backend/internal/engine) (pure, table tests), never in a handler.

```sh
cd backend && go test ./internal/service/jobs/...
```

Check: the test failed before the code and passes now.

## 5. Handler

A handler decodes the request, calls the service and encodes the response with the types generated from the contract. Nothing else.

In the example, the handler asks for a small interface instead of the whole service, so tests can pass a fake:

```go
type Getter interface {
	GetForRequester(ctx context.Context, id, requester uuid.UUID) (svc.Job, error)
}

func Mount(r chi.Router, s Getter, auth func(http.Handler) http.Handler) {
	r.With(auth).Get("/{id}", get(s))
}
```

Rules:

- Take the caller from `middleware.PrincipalFrom`, never from the request body.
- Answer errors with `middleware.WriteError(w, r, status, code, message)`. That gives the one envelope clients expect, with the request id.
- A bad id in the path is 404, not 400, when the resource is owned data.
- Answer success with the generated response type, for example `api.GetJob200JSONResponse`.
- `routes.go` exports `Routes(r, deps)`. The router already calls it for your domain. A new domain needs one line in [`router.go`](../../backend/internal/http/router.go), which is shared: ask for an `infra` issue.
- CSRF is applied to all of `/api/v1` for you. Add a rate limit with `d.RateLimit(...)` on routes that need one.

Tests, in the same package:

- **Behaviour**: no session gives 401, another account gives 404, the owner gets 200.
- **Contract**: every response is checked against the OpenAPI file with `contract.Validate`. A handler that drifts from the contract fails here.
- **Security inventory**: add the route to the table in [`securitytest/coverage_test.go`](../../backend/internal/securitytest/coverage_test.go). `TestRouteInventory` fails for any mounted route that is missing, so a route cannot ship without ownership, CSRF and rate-limit checks.

```sh
cd backend && go test ./internal/http/... ./internal/securitytest/...
```

Check: the contract check and the inventory test pass.

## 6. Web

A feature lives in `web/src/features/<feature>/`. A page in `web/src/app/` only renders it.

### Query

Write the call in the feature's `api.ts` with the typed client. The paths and types come from the generated schema, so a contract change that breaks a call fails `pnpm typecheck`.

```ts
import { browserApi } from "@/lib/api/client";
import type { components } from "@/lib/api/generated/schema";

export type Job = components["schemas"]["Job"];
export const jobKey = (jobId: string) => ["jobs", jobId] as const;

export async function fetchJob(jobId: string): Promise<Job> {
  const { data } = await browserApi().GET("/jobs/{id}", {
    params: { path: { id: jobId } },
  });
  if (!data) throw new Error("empty job answer");
  return data;
}
```

Use it with TanStack Query: `useQuery({ queryKey: jobKey(id), queryFn: () => fetchJob(id) })`. Keep the key in one place so mutations can invalidate it. `browserApi()` adds the CSRF header to writes; any non-2xx answer throws an `ApiError` with `status`, `code`, `requestId` and `fields`. Server components use `serverApi()` instead.

### Mock

Mock mode runs the UI without a backend, and most web tests use the same handlers. Add MSW handlers that answer like the real api, errors included, in `web/src/mocks/<domain>.ts`, and register them in [`handlers.ts`](../../web/src/mocks/handlers.ts). Sample data for one feature goes in `web/src/features/<feature>/mocks.ts`.

The job mock walks `queued`, `running`, `done` over successive polls, and can fail the first report of a version so retry can be tried. Test the mock itself: [`jobs.test.ts`](../../web/src/mocks/jobs.test.ts).

### Thai text

All user-facing text comes from `web/messages/th/<feature>.json`, read with next-intl. Never write text in a component and never show a spec code (`UC-`, `FR-`, `BR-`, `NFR-`) or an API `message` to a user. Map the error `code` to a catalogue key.

```sh
pnpm --dir web lint      # ESLint and the i18n lint, which fails on hard-coded text
```

Colours, spacing and type come from tokens: see [`web/README.md`](../../web/README.md).

### Tests

Vitest with Testing Library. Render the component with the mock handlers and assert what the user sees ([`reports.test.tsx`](../../web/src/features/reports/reports.test.tsx)).

```sh
pnpm --dir web test
pnpm --dir web exec vitest run src/mocks/jobs.test.ts    # one file
```

Try it by hand in mock mode: `NEXT_PUBLIC_API_MOCKS=1 corepack pnpm --dir web dev` ([dev.md](../runbooks/dev.md#b-web-only-with-mocks)).

Check: `pnpm --dir web lint`, `typecheck` and `test` pass. Screens match the hi-fi frame at desktop and mobile widths.

## 7. End-to-end tests

Two kinds, both Playwright. See [dev.md](../runbooks/dev.md#d-end-to-end-tests) for how to run them.

| Kind      | Folder       | Runs against                    | Use it for                                                     |
| --------- | ------------ | ------------------------------- | -------------------------------------------------------------- |
| Mock mode | `e2e/mock/`  | the web app with MSW, no Docker | Screens, themes, contrast, target size, flows that need no api |
| Real api  | `e2e/tests/` | the full compose stack          | Flows that cross web, api, database and worker                 |

Every page also passes the axe gate in `e2e-mock` (WCAG 2.2 AA). The example has both: a mock-mode flow in `report.spec.ts` and a real PDF in `report-flow.spec.ts`.

Check: a spec fails without your change and passes with it. Never skip a failing test.

## 8. Check, commit, open the PR

1. Run everything.

   ```sh
   make gen lint test
   ```

   Check: no failures and `git status` shows no stale generated files.

2. Commit in small steps, one logical change each. Conventional Commits, a scope from the fixed list, lowercase summary, header at most 72 characters, and the issue in the footer.

   ```text
   feat(jobs): read a job for its requester

   Refs: IO-58
   ```

   Check: `corepack pnpm exec commitlint --from origin/main` is silent.

3. Push and open a **draft** PR after the first commit. Title: `<type>(<scope>): <summary> (IO-<n>)`, or `(#<n>)` when the work comes from a GitHub issue ([Pull requests](../../CONTRIBUTING.md#pull-requests)). Fill the [PR template](../../.github/pull_request_template.md).
4. Rebase on `main` (never merge it into your branch), mark the PR ready, move the issue to In Review.
5. Answer review in new commits. A reviewer who did not write the code squash-merges when CI is green. Contract, migration, router, deploy and workflow changes need a human merge ([merge rules](../../CONTRIBUTING.md#merge-rules)).

Before you call it done, tick every line:

- [ ] Acceptance criteria met and ticked in the issue.
- [ ] Unit tests for services and the engine; integration tests for repositories and handlers.
- [ ] Handler responses match the OpenAPI file (contract test).
- [ ] Web screens match the hi-fi frame at desktop and mobile widths; all text is in the Thai catalogue.
- [ ] `make gen lint test` is clean and CI is green.
- [ ] No TODO left in owned code. No new dependency without a reason in the PR.

## Troubleshooting

| Symptom                                                      | Cause and fix                                                                                                                        |
| ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| CI `codegen` red: "Generated code is stale"                  | You changed a contract, query or migration and did not regenerate. Run `make gen`, commit the result                                 |
| `TestRouteInventory` fails                                   | A mounted route has no row in `securitytest/coverage_test.go`. Add it                                                                |
| Handler test: "response does not match the OpenAPI contract" | The handler returns a field, status or content type the contract does not declare. Fix the handler or, in a contract issue, the file |
| `pnpm typecheck` fails after `make gen`                      | The contract changed shape. Update the feature's `api.ts` and mocks to the new types                                                 |
| i18n lint fails                                              | Hard-coded text or a spec code in JSX or a catalogue. Move the text into `messages/th/<feature>.json`                                |
| An integration test cannot start a database                  | Docker is not running, or you lack permission to use it                                                                              |
| You need to edit `contracts/`, a migration or `router.go`    | Stop. Comment on the issue and ask for a `contract` or `infra` issue                                                                 |
