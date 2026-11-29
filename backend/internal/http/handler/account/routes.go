// Package account holds the account HTTP handlers (UC-04).
package account

import (
	"time"

	"github.com/go-chi/chi/v5"

	authh "github.com/suppakorn-tae/cre-website/backend/internal/http/handler/auth"
	"github.com/suppakorn-tae/cre-website/backend/internal/http/middleware"
	"github.com/suppakorn-tae/cre-website/backend/internal/platform/app"
	svc "github.com/suppakorn-tae/cre-website/backend/internal/service/account"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/audit"
)

// Routes registers the account endpoints under /account. Every route needs a
// session (d.Auth) and only ever touches the session's own account.
//
// Rate limits, per account (env <prefix>_LIMIT and <prefix>_WINDOW override
// the defaults): RL_ACCOUNT_PASSWORD, RL_ACCOUNT_DELETE, RL_ACCOUNT_SESSIONS (sign-out) and
// RL_ACCOUNT_SESSIONS_LIST (the device list, which reads the whole registry).
func Routes(r chi.Router, d app.Deps) {
	db, ok := d.DB.(svc.DB)
	if !ok || d.Auth == nil || d.Sessions == nil {
		return
	}
	h := handler{s: svc.New(db, d.Sessions, d.Valkey), sessions: d.Sessions}
	rl := d.RateLimit
	if rl == nil { // Deps built without WireAuth (router tests)
		rl = func(string, int, time.Duration, middleware.KeyFunc) app.Middleware { return app.PassThrough }
	}
	r.Use(d.Auth)
	r.Get("/", h.get)
	r.Patch("/", h.update)
	r.With(rl("RL_ACCOUNT_DELETE", 5, 15*time.Minute, keyAccount)).Delete("/", h.delete)
	r.With(rl("RL_ACCOUNT_PASSWORD", 10, 15*time.Minute, keyAccount)).Delete("/google", authh.UnlinkGoogleHandler(d)) // unlink Google, needs the password (IO-106, google.go in handler/auth)
	r.With(rl("RL_ACCOUNT_PASSWORD", 10, 15*time.Minute, keyAccount)).Put("/password", h.changePassword)

	// Sessions page (ASVS V7.5.2), only when the session registry is on.
	if d.Sessions.Registered() {
		sh := sessionsHandler{sessions: d.Sessions, audit: audit.New(audit.NewRepository()), db: db}
		end := rl("RL_ACCOUNT_SESSIONS", 30, 15*time.Minute, keyAccount)
		// The list has a limit of its own, so a page that refetches does not
		// use up the sign-out budget.
		r.With(rl("RL_ACCOUNT_SESSIONS_LIST", 120, 15*time.Minute, keyAccount)).Get("/sessions", sh.list)
		r.With(end).Delete("/sessions/others", sh.endOthers)
		r.With(end).Delete("/sessions/{session_id}", sh.endOne)
	}
}
