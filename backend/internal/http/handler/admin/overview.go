package admin

import (
	"net/http"

	"github.com/go-chi/chi/v5"

	"github.com/suppakorn-tae/cre-website/backend/internal/http/api"
	"github.com/suppakorn-tae/cre-website/backend/internal/http/middleware"
	svc "github.com/suppakorn-tae/cre-website/backend/internal/service/admin"
)

type overviewHandler struct{ s *svc.OverviewService }

// get serves GET /admin/overview (adminGetOverview): totals only (BR-21).
func (h overviewHandler) get(w http.ResponseWriter, r *http.Request) {
	o, err := h.s.Get(r.Context())
	if err != nil {
		middleware.WriteError(w, r, http.StatusInternalServerError, "internal", "request failed")
		return
	}
	growth := make([]api.AdminOverviewMonth, len(o.Growth))
	for i, m := range o.Growth {
		growth[i] = api.AdminOverviewMonth{
			Month: m.Month, NewUsers: m.NewUsers, NewProjects: m.NewProjects, NewVersions: m.NewVersions,
		}
	}
	writeJSON(w, http.StatusOK, api.AdminOverview{
		UserCount: o.Users, ActiveUserCount: o.ActiveUsers,
		ActiveWindowMinutes: int(svc.ActiveWindow.Minutes()),
		ProjectCount:        o.Projects, VersionCount: o.Versions,
		VersionsPerProject: float32(o.VersionsPerProject),
		Growth:             growth, GeneratedAt: o.GeneratedAt,
	})
}

func mountOverview(r chi.Router, s *svc.OverviewService) {
	r.Get("/overview", overviewHandler{s: s}.get)
}
