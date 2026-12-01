package admin

import (
	"context"
	"fmt"
	"math"
	"time"

	"github.com/google/uuid"

	"github.com/suppakorn-tae/cre-website/backend/internal/dal"
	"github.com/suppakorn-tae/cre-website/backend/internal/dal/sqlc"
)

// ActiveWindow is how recent a request must be for an account to count as
// active now on the admin overview (FR-58).
const ActiveWindow = 15 * time.Minute

// ActiveCounter counts accounts with a session used since a time. The
// session service implements it.
type ActiveCounter interface {
	CountActive(ctx context.Context, accountIDs []string, since time.Time) (int, error)
}

// OverviewStore is the part of the queries the overview reads.
type OverviewStore interface {
	AdminOverviewTotals(ctx context.Context) (sqlc.AdminOverviewTotalsRow, error)
	AdminActiveAccountIDs(ctx context.Context) ([]uuid.UUID, error)
	AdminOverviewGrowth(ctx context.Context, now time.Time) ([]sqlc.AdminOverviewGrowthRow, error)
}

// Month is one month of the growth series.
type Month struct {
	Month                              string // YYYY-MM, Asia/Bangkok
	NewUsers, NewProjects, NewVersions int
}

// Overview holds totals across all users only, never per user or per
// project (BR-21).
type Overview struct {
	Users, ActiveUsers, Projects, Versions int
	VersionsPerProject                     float64 // rounded to 2 decimals
	Growth                                 []Month // 12 months, oldest first
	GeneratedAt                            time.Time
}

// OverviewService builds the admin overview.
type OverviewService struct {
	store  OverviewStore
	active ActiveCounter
	now    func() time.Time
}

// NewOverviewService builds the service on a pool (or any DBTX).
func NewOverviewService(db dal.DBTX, active ActiveCounter) *OverviewService {
	return &OverviewService{store: sqlc.New(db), active: active, now: time.Now}
}

// Get returns the overview figures.
func (s *OverviewService) Get(ctx context.Context) (Overview, error) {
	now := s.now()
	t, err := s.store.AdminOverviewTotals(ctx)
	if err != nil {
		return Overview{}, fmt.Errorf("admin: overview totals: %w", err)
	}
	o := Overview{
		Users: int(t.UserCount), Projects: int(t.ProjectCount), Versions: int(t.VersionCount),
		GeneratedAt: now.UTC(),
	}
	if o.Projects > 0 {
		o.VersionsPerProject = math.Round(float64(o.Versions)/float64(o.Projects)*100) / 100
	}
	if s.active != nil {
		ids, err := s.store.AdminActiveAccountIDs(ctx)
		if err != nil {
			return Overview{}, fmt.Errorf("admin: overview accounts: %w", err)
		}
		keys := make([]string, len(ids))
		for i, id := range ids {
			keys[i] = id.String()
		}
		if o.ActiveUsers, err = s.active.CountActive(ctx, keys, now.Add(-ActiveWindow)); err != nil {
			return Overview{}, fmt.Errorf("admin: overview active: %w", err)
		}
	}
	rows, err := s.store.AdminOverviewGrowth(ctx, now)
	if err != nil {
		return Overview{}, fmt.Errorf("admin: overview growth: %w", err)
	}
	o.Growth = make([]Month, len(rows))
	for i, r := range rows {
		o.Growth[i] = Month{Month: r.Month, NewUsers: int(r.NewUsers), NewProjects: int(r.NewProjects), NewVersions: int(r.NewVersions)}
	}
	return o, nil
}
