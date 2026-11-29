package account

import (
	"errors"
	"log/slog"
	"net/http"
	"regexp"

	"github.com/go-chi/chi/v5"

	"github.com/suppakorn-tae/cre-website/backend/internal/dal"
	"github.com/suppakorn-tae/cre-website/backend/internal/http/api"
	"github.com/suppakorn-tae/cre-website/backend/internal/http/middleware"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/audit"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/session"
)

// sessionsHandler serves the sessions page (ASVS V7.5.2): list the
// account's signed-in devices and sign out one or all of the others. Every
// call works only on the caller's own registry, so another account's
// session is never listed or ended. CSRF is checked by the /api/v1 group.
type sessionsHandler struct {
	sessions *session.Service
	audit    *audit.Service
	db       dal.DBTX
}

var sessionIDPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{16,64}$`)

func toDeviceSession(i session.Info, current string) api.DeviceSession {
	out := api.DeviceSession{
		Id: i.ID, Browser: api.SessionBrowser(i.Browser), Os: api.SessionOS(i.OS),
		SignedInAt: i.SignedInAt, LastActiveAt: i.LastActive, ExpiresAt: i.ExpiresAt,
		KeepLoggedIn: i.Remember, Current: i.ID == current,
	}
	if !out.Browser.Valid() {
		out.Browser = api.SessionBrowserOther
	}
	if !out.Os.Valid() {
		out.Os = api.SessionOSOther
	}
	if i.Network != "" {
		n := i.Network
		out.Network = &n
	}
	return out
}

func (h sessionsHandler) list(w http.ResponseWriter, r *http.Request) {
	p, _, ok := self(w, r)
	if !ok {
		return
	}
	infos, err := h.sessions.List(r.Context(), p.AccountID)
	if err != nil {
		h.internal(w, r, "list sessions", err)
		return
	}
	normal, remember := h.sessions.IdleTimeouts()
	out := api.DeviceSessionList{
		Items:                      make([]api.DeviceSession, 0, len(infos)),
		IdleTimeoutSeconds:         int(normal.Seconds()),
		RememberIdleTimeoutSeconds: int(remember.Seconds()),
	}
	for _, i := range infos {
		out.Items = append(out.Items, toDeviceSession(i, p.SessionID))
	}
	writeJSON(w, http.StatusOK, out)
}

// endOne serves DELETE /account/sessions/{session_id}. The audit row is
// written before the session ends, so no sign-out goes unrecorded.
func (h sessionsHandler) endOne(w http.ResponseWriter, r *http.Request) {
	p, id, ok := self(w, r)
	if !ok {
		return
	}
	sid := chi.URLParam(r, "session_id")
	if sid == p.SessionID {
		middleware.WriteError(w, r, http.StatusConflict, "current_session", "use log out to end this session")
		return
	}
	infos, err := h.sessions.List(r.Context(), p.AccountID)
	if err != nil {
		h.internal(w, r, "end session", err)
		return
	}
	var target *session.Info
	for i := range infos {
		if infos[i].ID == sid {
			target = &infos[i]
		}
	}
	if !sessionIDPattern.MatchString(sid) || target == nil {
		middleware.WriteError(w, r, http.StatusNotFound, "not_found", "no such session")
		return
	}
	ctx := audit.WithClientIP(audit.WithActor(r.Context(), id), middleware.ClientIP(r.Context()))
	if err := h.audit.Record(ctx, h.db, audit.Entry{
		Action: audit.SessionRevoke, TargetType: "session", TargetID: sid,
		Old: map[string]any{
			"browser": target.Browser, "os": target.OS, "network": target.Network,
			"signed_in_at": target.SignedInAt, "last_active_at": target.LastActive,
		},
	}); err != nil {
		h.internal(w, r, "end session: audit", err)
		return
	}
	switch err := h.sessions.End(r.Context(), p.AccountID, sid); {
	case errors.Is(err, session.ErrNoSession):
		// It ended by itself between the read and now.
		middleware.WriteError(w, r, http.StatusNotFound, "not_found", "no such session")
	case err != nil:
		h.internal(w, r, "end session", err)
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}

// endOthers serves DELETE /account/sessions/others.
func (h sessionsHandler) endOthers(w http.ResponseWriter, r *http.Request) {
	p, id, ok := self(w, r)
	if !ok {
		return
	}
	infos, err := h.sessions.List(r.Context(), p.AccountID)
	if err != nil {
		h.internal(w, r, "end other sessions", err)
		return
	}
	var others []string
	for _, i := range infos {
		if i.ID != p.SessionID {
			others = append(others, i.ID)
		}
	}
	if len(others) == 0 {
		writeJSON(w, http.StatusOK, api.EndOtherSessionsResult{Ended: 0})
		return
	}
	ctx := audit.WithClientIP(audit.WithActor(r.Context(), id), middleware.ClientIP(r.Context()))
	if err := h.audit.Record(ctx, h.db, audit.Entry{
		Action: audit.SessionRevokeOthers, TargetType: "account", TargetID: id.String(),
		Old: map[string]any{"sessions": others},
	}); err != nil {
		h.internal(w, r, "end other sessions: audit", err)
		return
	}
	n, err := h.sessions.EndOthers(r.Context(), p.AccountID, p.SessionID)
	if err != nil {
		h.internal(w, r, "end other sessions", err)
		return
	}
	writeJSON(w, http.StatusOK, api.EndOtherSessionsResult{Ended: n})
}

func (sessionsHandler) internal(w http.ResponseWriter, r *http.Request, what string, err error) {
	slog.ErrorContext(r.Context(), what+" failed", "error", err)
	middleware.WriteError(w, r, http.StatusInternalServerError, "internal", "request failed")
}
