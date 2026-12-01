package admin

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/suppakorn-tae/cre-website/backend/internal/dal/sqlc"
)

type fakeOverviewStore struct {
	totals sqlc.AdminOverviewTotalsRow
	ids    []uuid.UUID
	growth []sqlc.AdminOverviewGrowthRow
	gotNow time.Time
}

func (f *fakeOverviewStore) AdminOverviewTotals(context.Context) (sqlc.AdminOverviewTotalsRow, error) {
	return f.totals, nil
}

func (f *fakeOverviewStore) AdminActiveAccountIDs(context.Context) ([]uuid.UUID, error) {
	return f.ids, nil
}

func (f *fakeOverviewStore) AdminOverviewGrowth(_ context.Context, now time.Time) ([]sqlc.AdminOverviewGrowthRow, error) {
	f.gotNow = now
	return f.growth, nil
}

type fakeActive struct {
	n     int
	err   error
	ids   []string
	since time.Time
}

func (f *fakeActive) CountActive(_ context.Context, ids []string, since time.Time) (int, error) {
	f.ids, f.since = ids, since
	return f.n, f.err
}

func TestOverviewTotalsAverageAndActiveWindow(t *testing.T) {
	now := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	id := uuid.New()
	st := &fakeOverviewStore{
		totals: sqlc.AdminOverviewTotalsRow{UserCount: 4, ProjectCount: 3, VersionCount: 7},
		ids:    []uuid.UUID{id},
		growth: []sqlc.AdminOverviewGrowthRow{{Month: "2026-12", NewUsers: 1, NewProjects: 2, NewVersions: 3}},
	}
	act := &fakeActive{n: 1}
	s := &OverviewService{store: st, active: act, now: func() time.Time { return now }}
	o, err := s.Get(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if o.Users != 4 || o.Projects != 3 || o.Versions != 7 || o.ActiveUsers != 1 {
		t.Errorf("totals = %+v", o)
	}
	if o.VersionsPerProject != 2.33 {
		t.Errorf("average = %v, want 2.33 (7/3 rounded)", o.VersionsPerProject)
	}
	if want := now.Add(-15 * time.Minute); !act.since.Equal(want) || len(act.ids) != 1 || act.ids[0] != id.String() {
		t.Errorf("CountActive(%v, %v), want the active accounts since %v", act.ids, act.since, want)
	}
	if !st.gotNow.Equal(now) || len(o.Growth) != 1 || o.Growth[0].NewVersions != 3 {
		t.Errorf("growth = %+v (now %v)", o.Growth, st.gotNow)
	}
}

func TestOverviewNoProjectsAverageIsZero(t *testing.T) {
	s := &OverviewService{store: &fakeOverviewStore{}, now: time.Now}
	o, err := s.Get(context.Background())
	if err != nil || o.VersionsPerProject != 0 || o.ActiveUsers != 0 {
		t.Fatalf("got %+v, %v", o, err)
	}
}

func TestOverviewActiveFailureIsAnError(t *testing.T) {
	s := &OverviewService{store: &fakeOverviewStore{}, active: &fakeActive{err: errors.New("down")}, now: time.Now}
	if _, err := s.Get(context.Background()); err == nil {
		t.Fatal("a registry failure must not show 0 active users")
	}
}
