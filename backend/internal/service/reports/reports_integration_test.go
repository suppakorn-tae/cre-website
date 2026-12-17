package reports_test

import (
	"context"
	"errors"
	"io"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/queue"
	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/s3"
	"github.com/suppakorn-tae/cre-website/backend/internal/dal/sqlc"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/jobs"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/reports"
	"github.com/suppakorn-tae/cre-website/backend/internal/testutil"
)

type recorder struct {
	mu   sync.Mutex
	sent []string
}

type enq struct{ *recorder }

func (e enq) Enqueue(_ context.Context, kind string, payload []byte, q string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.sent = append(e.sent, kind+" "+string(payload)+" "+q)
	return nil
}

type store map[string]string

func (s store) Get(_ context.Context, key string) (io.ReadCloser, error) {
	v, ok := s[key]
	if !ok {
		return nil, s3.ErrNotFound
	}
	return io.NopCloser(strings.NewReader(v)), nil
}

type env struct {
	pool    *pgxpool.Pool
	svc     *reports.Service
	rec     *recorder
	files   store
	owner   uuid.UUID
	project uuid.UUID
}

func setup(t *testing.T) env {
	t.Helper()
	if testing.Short() {
		t.Skip("integration test needs Docker")
	}
	pool := testutil.NewDB(t)
	rec := &recorder{}
	files := store{}
	acct := testutil.NewAccount(t, pool)
	proj := testutil.NewProject(t, pool, acct.ID)
	return env{
		pool: pool, rec: rec, files: files,
		svc:   reports.New(pool, pool, jobs.New(pool, enq{rec}), files, nil),
		owner: uuid.MustParse(acct.ID), project: uuid.MustParse(proj.ID),
	}
}

// submitted adds a submitted version with one result.
func (e env) submitted(t *testing.T) uuid.UUID {
	t.Helper()
	v := testutil.NewVersionWithSnapshot(t, e.pool, e.project.String())
	var code string
	if err := e.pool.QueryRow(context.Background(), `SELECT code FROM indicator ORDER BY code LIMIT 1`).Scan(&code); err != nil {
		t.Fatal(err)
	}
	testutil.NewAnswer(t, e.pool, v.ID, code)
	testutil.NewResult(t, e.pool, v.ID, code)
	testutil.SubmitVersion(t, e.pool, v.ID)
	return uuid.MustParse(v.ID)
}

func (e env) softDeleteVersion(t *testing.T, id uuid.UUID) {
	t.Helper()
	if _, err := e.pool.Exec(context.Background(), `UPDATE assessment_version SET deleted_at = now() WHERE id = $1`, id); err != nil {
		t.Fatal(err)
	}
}

func TestRequestCreatesJobOnceAndEnqueues(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)

	id, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	again, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil || again != id {
		t.Fatalf("repeat: id = %v err = %v, want %v", again, err, id)
	}
	if len(e.rec.sent) != 1 || e.rec.sent[0] != "report "+id.String()+" "+queue.Reports {
		t.Fatalf("sent = %v", e.rec.sent)
	}
}

func TestRequestDraftIsNotSubmitted(t *testing.T) {
	e := setup(t)
	v := testutil.NewVersionWithSnapshot(t, e.pool, e.project.String())
	_, err := e.svc.Request(context.Background(), e.owner, e.project, uuid.MustParse(v.ID))
	if !errors.Is(err, reports.ErrNotSubmitted) {
		t.Fatalf("err = %v, want ErrNotSubmitted", err)
	}
}

func TestRequestDeletedOrForeignIsNotFound(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)
	if _, err := e.svc.Request(ctx, uuid.New(), e.project, v); !errors.Is(err, reports.ErrNotFound) {
		t.Fatalf("other account: err = %v", err)
	}
	e.softDeleteVersion(t, v)
	if _, err := e.svc.Request(ctx, e.owner, e.project, v); !errors.Is(err, reports.ErrNotFound) {
		t.Fatalf("deleted: err = %v", err)
	}
}

func TestDownloadStatesAndOwnerCheck(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)
	id, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.Download(ctx, e.owner, id); !errors.Is(err, reports.ErrNotReady) {
		t.Fatalf("queued: err = %v, want ErrNotReady", err)
	}

	js := jobs.New(e.pool, enq{e.rec})
	j, err := js.MarkRunning(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if err := js.MarkDone(ctx, j); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.Download(ctx, e.owner, id); !errors.Is(err, reports.ErrFileMissing) {
		t.Fatalf("no file: err = %v, want ErrFileMissing", err)
	}

	e.files[jobs.ObjectKey(jobs.KindReport, id)] = "%PDF"
	f, err := e.svc.Download(ctx, e.owner, id)
	if err != nil {
		t.Fatal(err)
	}
	_ = f.Body.Close()
	if !strings.HasPrefix(f.Disposition, "attachment;") || !strings.Contains(f.Disposition, ".pdf") {
		t.Fatalf("disposition = %q", f.Disposition)
	}

	if _, err := e.svc.Download(ctx, uuid.New(), id); !errors.Is(err, reports.ErrNotFound) {
		t.Fatalf("other account: err = %v, want ErrNotFound", err)
	}
	e.softDeleteVersion(t, v)
	if _, err := e.svc.Download(ctx, e.owner, id); !errors.Is(err, reports.ErrNotFound) {
		t.Fatalf("deleted version: err = %v, want ErrNotFound", err)
	}
}

func TestRequestNewJobAfterResubmitOrFailure(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)
	first, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.pool.Exec(ctx, `UPDATE assessment_version SET submission_no = submission_no + 1,
		submitted_at = now() WHERE id = $1`, v); err != nil {
		t.Fatal(err)
	}
	second, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil || second == first {
		t.Fatalf("after resubmit: id = %v err = %v, want a new job", second, err)
	}

	js := jobs.New(e.pool, enq{e.rec})
	if err := js.MarkFailed(ctx, second, "boom"); err != nil {
		t.Fatal(err)
	}
	// The failed job does not count and the older one is stale: a new job.
	third, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil || third == first || third == second {
		t.Fatalf("after failure: id = %v err = %v", third, err)
	}
	if again, err := e.svc.Request(ctx, e.owner, e.project, v); err != nil || again != third {
		t.Fatalf("repeat: id = %v err = %v, want %v", again, err, third)
	}
}

// finish takes a report job through running to done, the way the worker does.
func (e env) finish(t *testing.T, id uuid.UUID) {
	t.Helper()
	js := jobs.New(e.pool, enq{e.rec})
	j, err := js.MarkRunning(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	if err := js.MarkDone(context.Background(), j); err != nil {
		t.Fatal(err)
	}
}

// projectCode reads a code column of the test project.
func (e env) projectCode(t *testing.T, column string) string {
	t.Helper()
	var c string
	if err := e.pool.QueryRow(context.Background(), `SELECT `+column+` FROM project WHERE id = $1`, e.project).Scan(&c); err != nil {
		t.Fatal(err)
	}
	return c
}

// A project edit whose transaction began before the report request but
// commits after the worker read the data is not in that PDF. The statement
// stamps updated_at when it runs (clock_timestamp), not when the transaction
// began (now), so the stamp falls after the job and the next request renders.
func TestRequestRendersAgainWhenEditCommitsAfterWorkerStarted(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)

	edit, err := e.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = edit.Rollback(ctx) }()
	// The transaction starts (now() is fixed here) before the request.
	if _, err := edit.Exec(ctx, `SELECT 1`); err != nil {
		t.Fatal(err)
	}

	first, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	e.finish(t, first) // the worker has read the data by now

	n, err := sqlc.New(edit).UpdateProject(ctx, sqlc.UpdateProjectParams{
		Name: "Edited", Nickname: "EDT1", IslandCode: e.projectCode(t, "island_code"),
		TypeCode: e.projectCode(t, "type_code"), ValueBaht: "1000", ProgressPct: 10,
		StartDate: pgtype.Date{Time: time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC), Valid: true},
		EndDate:   pgtype.Date{Time: time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC), Valid: true},
		ID:        e.project, OwnerID: e.owner,
	})
	if err != nil || n != 1 {
		t.Fatalf("update project: rows = %d err = %v", n, err)
	}
	if err := edit.Commit(ctx); err != nil {
		t.Fatal(err)
	}

	second, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	if second == first {
		t.Fatal("the edit committed after the worker started, but the old PDF was reused")
	}
}

func TestRequestReusesDoneReportWhenNothingChanged(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)
	first, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	e.finish(t, first)
	e.files[jobs.ObjectKey(jobs.KindReport, first)] = "%PDF"
	if again, err := e.svc.Request(ctx, e.owner, e.project, v); err != nil || again != first {
		t.Fatalf("repeat: id = %v err = %v, want %v", again, err, first)
	}
	if len(e.rec.sent) != 1 {
		t.Fatalf("sent = %v, want one enqueue", e.rec.sent)
	}
}

func TestDownloadReplacedReportIsExpired(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)
	id, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	e.finish(t, id)
	if _, err := e.pool.Exec(ctx, `UPDATE job SET status = 'expired' WHERE id = $1`, id); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.Download(ctx, e.owner, id); !errors.Is(err, reports.ErrExpired) {
		t.Fatalf("err = %v, want ErrExpired", err)
	}
}

// The file of a done report can be lost (a new storage volume after a
// restore, an object deleted by hand). Nothing else changed, but the report
// cannot be downloaded, so asking again renders it again instead of handing
// back the dead job.
func TestRequestRendersAgainWhenFileMissing(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)
	first, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	e.finish(t, first) // done, and the store has no file

	second, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil || second == first {
		t.Fatalf("id = %v err = %v, want a new job", second, err)
	}
	if len(e.rec.sent) != 2 || e.rec.sent[1] != "report "+second.String()+" "+queue.Reports {
		t.Fatalf("sent = %v, want the new job enqueued", e.rec.sent)
	}
	// The new job is the current one while it renders.
	if again, err := e.svc.Request(ctx, e.owner, e.project, v); err != nil || again != second {
		t.Fatalf("repeat: id = %v err = %v, want %v", again, err, second)
	}
	if len(e.rec.sent) != 2 {
		t.Fatalf("sent = %v, want no third enqueue", e.rec.sent)
	}

	// Once it is done and its file is stored, it stays the current report.
	e.finish(t, second)
	e.files[jobs.ObjectKey(jobs.KindReport, second)] = "%PDF"
	if again, err := e.svc.Request(ctx, e.owner, e.project, v); err != nil || again != second {
		t.Fatalf("after render: id = %v err = %v, want %v", again, err, second)
	}
}

// failingStore reports a storage error that is not "not found".
type failingStore struct{}

func (failingStore) Get(context.Context, string) (io.ReadCloser, error) {
	return nil, errors.New("storage unreachable")
}

// A storage outage must not look like a lost file: no new job is made, so a
// healthy report is never rendered again because storage was down.
func TestRequestStorageErrorMakesNoJob(t *testing.T) {
	ctx := context.Background()
	e := setup(t)
	v := e.submitted(t)
	first, err := e.svc.Request(ctx, e.owner, e.project, v)
	if err != nil {
		t.Fatal(err)
	}
	e.finish(t, first)

	svc := reports.New(e.pool, e.pool, jobs.New(e.pool, enq{e.rec}), failingStore{}, nil)
	if id, err := svc.Request(ctx, e.owner, e.project, v); err == nil {
		t.Fatalf("id = %v, want the storage error", id)
	}
	var n int
	if err := e.pool.QueryRow(ctx, `SELECT count(*) FROM report_job`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 1 || len(e.rec.sent) != 1 {
		t.Fatalf("report jobs = %d, sent = %v, want 1 and 1", n, e.rec.sent)
	}
}
