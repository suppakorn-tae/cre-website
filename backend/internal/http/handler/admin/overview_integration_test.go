package admin_test

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/suppakorn-tae/cre-website/backend/internal/testutil"
)

type overviewBody struct {
	UserCount           int     `json:"user_count"`
	ActiveUserCount     int     `json:"active_user_count"`
	ActiveWindowMinutes int     `json:"active_window_minutes"`
	ProjectCount        int     `json:"project_count"`
	VersionCount        int     `json:"version_count"`
	VersionsPerProject  float64 `json:"versions_per_project"`
	Growth              []struct {
		Month       string `json:"month"`
		NewUsers    int    `json:"new_users"`
		NewProjects int    `json:"new_projects"`
		NewVersions int    `json:"new_versions"`
	} `json:"growth"`
}

func TestOverviewTotalsOnly(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	a := admin2(t, e.db)
	u := testutil.NewAccount(t, e.db)
	gone := testutil.NewAccount(t, e.db)
	if _, err := e.own.Exec(ctx, `UPDATE account SET status = 'deactivated' WHERE id = $1`, gone.ID); err != nil {
		t.Fatal(err)
	}
	p1 := testutil.NewProject(t, e.db, u.ID)
	p2 := testutil.NewProject(t, e.db, a.ID)
	deleted := testutil.NewProject(t, e.db, u.ID)
	testutil.NewVersionWithSnapshot(t, e.db, p1.ID)
	testutil.NewVersionWithSnapshot(t, e.db, p1.ID)
	testutil.NewVersionWithSnapshot(t, e.db, p2.ID)
	dv := testutil.NewVersionWithSnapshot(t, e.db, p2.ID)
	testutil.NewVersionWithSnapshot(t, e.db, deleted.ID)
	for _, q := range []struct {
		sql string
		id  string
	}{
		{`UPDATE project SET deleted_at = now() WHERE id = $1`, deleted.ID},
		{`UPDATE assessment_version SET deleted_at = now() WHERE id = $1`, dv.ID},
		// A project from 13 months ago counts in the totals, not in the growth.
		{`UPDATE project SET created_at = now() - interval '13 months' WHERE id = $1`, p2.ID},
	} {
		if _, err := e.own.Exec(ctx, q.sql, q.id); err != nil {
			t.Fatal(err)
		}
	}

	resp := e.do(t, a, http.MethodGet, "/overview", "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	var raw json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatal(err)
	}
	var o overviewBody
	if err := json.Unmarshal(raw, &o); err != nil {
		t.Fatal(err)
	}
	// Live data only: 2 active accounts, 2 projects, 3 versions.
	if o.UserCount != 2 || o.ProjectCount != 2 || o.VersionCount != 3 || o.VersionsPerProject != 1.5 {
		t.Errorf("totals = %+v, want users 2, projects 2, versions 3, average 1.5", o)
	}
	if o.ActiveWindowMinutes != 15 || o.ActiveUserCount != 0 {
		t.Errorf("active = %d in %d min, want 0 in 15 (no registry in this test)", o.ActiveUserCount, o.ActiveWindowMinutes)
	}
	if len(o.Growth) != 12 {
		t.Fatalf("growth has %d months, want 12", len(o.Growth))
	}
	bkk, _ := time.LoadLocation("Asia/Bangkok")
	cur := o.Growth[11]
	if want := time.Now().In(bkk).Format("2006-01"); cur.Month != want {
		t.Errorf("last month = %s, want %s", cur.Month, want)
	}
	if cur.NewUsers != 2 || cur.NewProjects != 1 || cur.NewVersions != 3 {
		t.Errorf("this month = %+v, want 2 users, 1 project, 3 versions", cur)
	}
	// Never per user or per project (BR-21).
	for _, leak := range []string{u.ID, p1.ID, "Test project", "@example.test"} {
		if strings.Contains(string(raw), leak) {
			t.Errorf("overview leaks %q: %s", leak, raw)
		}
	}
}

func TestOverviewAdminOnly(t *testing.T) {
	e := setup(t)
	u := testutil.NewAccount(t, e.db)
	if got := e.do(t, u, http.MethodGet, "/overview", "").StatusCode; got != http.StatusForbidden {
		t.Fatalf("status = %d, want 403", got)
	}
}
