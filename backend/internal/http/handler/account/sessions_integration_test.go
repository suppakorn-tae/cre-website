package account

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/suppakorn-tae/cre-website/backend/internal/http/api"
	"github.com/suppakorn-tae/cre-website/backend/internal/http/middleware"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/session"
	"github.com/suppakorn-tae/cre-website/backend/internal/testutil/contract"
)

const (
	uaDesktop = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
	uaPhone   = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
	csrfValue = "0123456789abcdef0123456789abcdef"
)

// newSessionsEnv is newEnv with the session registry on (idle as given) and
// the CSRF guard in front, as router.go mounts it.
func newSessionsEnv(t *testing.T, idle time.Duration) env {
	t.Helper()
	e := newEnv(t)
	d := e.d
	d.Config.SessionIdleTimeout, d.Config.RememberIdleTimeout = idle, idle
	if err := d.WireAuth(e.pool, e.cache); err != nil {
		t.Fatal(err)
	}
	r := chi.NewRouter()
	r.Use(middleware.RequestID, middleware.RealIP(nil), d.CSRF)
	r.Route("/api/v1/account", func(r chi.Router) { Routes(r, d) })
	e.h, e.d = r, d
	return e
}

// signIn issues and registers a session, as a sign-in handler does.
func (e env) signIn(t *testing.T, id, ua string) string {
	t.Helper()
	tok, exp := e.d.Sessions.Issue(id, 1, false)
	if err := e.d.Sessions.Begin(context.Background(), httptest.NewRecorder(), tok, exp, false,
		session.Device{UserAgent: ua, IP: "203.0.113.50"}); err != nil {
		t.Fatal(err)
	}
	return tok
}

// send is do with the CSRF cookie and header (csrf false leaves them out).
func (e env) send(t *testing.T, method, path, token string, csrf bool) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, "https://app.example.com/api/v1/account"+path, nil)
	req.Header.Set("Origin", "https://app.example.com")
	if token != "" {
		req.AddCookie(&http.Cookie{Name: session.CookieName, Value: token}) //nolint:gosec // G124: test request cookie
	}
	if csrf {
		req.AddCookie(&http.Cookie{Name: middleware.CSRFCookie, Value: csrfValue}) //nolint:gosec // G124: test request cookie
		req.Header.Set(middleware.CSRFHeader, csrfValue)
	}
	w := httptest.NewRecorder()
	e.h.ServeHTTP(w, req)
	if e.spec != nil && w.Code != http.StatusForbidden {
		if err := contract.Validate(e.spec, req, w.Result()); err != nil {
			t.Errorf("%s %s -> %d does not match the contract: %v", method, path, w.Code, err)
		}
	}
	return w
}

func listOf(t *testing.T, w *httptest.ResponseRecorder) api.DeviceSessionList {
	t.Helper()
	var l api.DeviceSessionList
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &l) != nil {
		t.Fatalf("list: %d %s", w.Code, w.Body)
	}
	return l
}

func auditRows(t *testing.T, e env, action string) (n int, actor, target string) {
	t.Helper()
	err := e.pool.QueryRow(context.Background(),
		`SELECT count(*), coalesce(max(admin_id::text), ''), coalesce(max(target_id), '')
		   FROM audit_log WHERE action = $1`, action).Scan(&n, &actor, &target)
	if err != nil {
		t.Fatal(err)
	}
	return n, actor, target
}

func TestSessionsListAndEnd(t *testing.T) {
	e := newSessionsEnv(t, 30*time.Minute)
	desk := e.signIn(t, pwID, uaDesktop)
	phone := e.signIn(t, pwID, uaPhone)
	other := e.signIn(t, otherID, uaDesktop)

	if w := e.send(t, "GET", "/sessions", "", false); w.Code != 401 {
		t.Fatalf("no session: %d", w.Code)
	}
	l := listOf(t, e.send(t, "GET", "/sessions", desk, false))
	if len(l.Items) != 2 || l.IdleTimeoutSeconds != 1800 {
		t.Fatalf("list: %+v", l)
	}
	var phoneID, deskID string
	for _, s := range l.Items {
		if s.Network == nil || *s.Network != "203.0.113.0/24" {
			t.Errorf("network: %+v", s)
		}
		switch {
		case s.Current && s.Browser == api.SessionBrowserChrome && s.Os == api.SessionOSWindows:
			deskID = s.Id
		case !s.Current && s.Browser == api.SessionBrowserSafari && s.Os == api.SessionOSIos:
			phoneID = s.Id
		default:
			t.Errorf("unexpected row: %+v", s)
		}
	}
	otherID := listOf(t, e.send(t, "GET", "/sessions", other, false)).Items[0].Id

	// CSRF: a sign-out without the token is refused.
	if w := e.send(t, "DELETE", "/sessions/"+phoneID, desk, false); w.Code != 403 {
		t.Fatalf("no csrf: %d", w.Code)
	}
	// Another account's session is not found, and it stays signed in.
	if w := e.send(t, "DELETE", "/sessions/"+otherID, desk, true); w.Code != 404 {
		t.Fatalf("other account's session: %d %s", w.Code, w.Body)
	}
	if w := e.send(t, "GET", "/sessions", other, false); w.Code != 200 {
		t.Fatalf("other account signed out: %d", w.Code)
	}
	if w := e.send(t, "DELETE", "/sessions/"+deskID, desk, true); w.Code != 409 ||
		!strings.Contains(w.Body.String(), "current_session") {
		t.Fatalf("this device: %d %s", w.Code, w.Body)
	}
	if w := e.send(t, "DELETE", "/sessions/not-a-session-id!", desk, true); w.Code != 404 {
		t.Fatalf("bad id: %d", w.Code)
	}
	if n, _, _ := auditRows(t, e, "session_revoke"); n != 0 {
		t.Fatalf("refused calls wrote %d audit rows", n)
	}

	if w := e.send(t, "DELETE", "/sessions/"+phoneID, desk, true); w.Code != 204 {
		t.Fatalf("end phone: %d %s", w.Code, w.Body)
	}
	if w := e.send(t, "GET", "", phone, false); w.Code != 401 {
		t.Fatalf("ended phone still signed in: %d", w.Code)
	}
	if w := e.send(t, "GET", "", desk, false); w.Code != 200 {
		t.Fatalf("this device signed out: %d", w.Code)
	}
	if n, actor, target := auditRows(t, e, "session_revoke"); n != 1 || actor != pwID || target != phoneID {
		t.Fatalf("audit: %d rows, actor %s, target %s", n, actor, target)
	}
	if w := e.send(t, "DELETE", "/sessions/"+phoneID, desk, true); w.Code != 404 {
		t.Fatalf("end twice: %d", w.Code)
	}
}

func TestSessionsEndOthers(t *testing.T) {
	e := newSessionsEnv(t, 30*time.Minute)
	this := e.signIn(t, pwID, uaDesktop)
	a := e.signIn(t, pwID, uaPhone)
	b := e.signIn(t, pwID, uaPhone)
	other := e.signIn(t, otherID, uaPhone)

	if w := e.send(t, "DELETE", "/sessions/others", this, false); w.Code != 403 {
		t.Fatalf("no csrf: %d", w.Code)
	}
	w := e.send(t, "DELETE", "/sessions/others", this, true)
	var res api.EndOtherSessionsResult
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &res) != nil || res.Ended != 2 {
		t.Fatalf("end others: %d %s", w.Code, w.Body)
	}
	for _, tok := range []string{a, b} {
		if w := e.send(t, "GET", "", tok, false); w.Code != 401 {
			t.Fatalf("other device still signed in: %d", w.Code)
		}
	}
	for _, tok := range []string{this, other} {
		if w := e.send(t, "GET", "", tok, false); w.Code != 200 {
			t.Fatalf("signed out by mistake: %d", w.Code)
		}
	}
	if n, actor, target := auditRows(t, e, "session_revoke_others"); n != 1 || actor != pwID || target != pwID {
		t.Fatalf("audit: %d rows, actor %s, target %s", n, actor, target)
	}
	// Nothing left to end: no second audit row.
	if w := e.send(t, "DELETE", "/sessions/others", this, true); !strings.Contains(w.Body.String(), `"ended":0`) {
		t.Fatalf("second call: %s", w.Body)
	}
	if n, _, _ := auditRows(t, e, "session_revoke_others"); n != 1 {
		t.Fatalf("audit rows after a no-op: %d", n)
	}
}

// Both sign-out routes share one limit per account (RL_ACCOUNT_SESSIONS, 30
// per 15 minutes); another account is not limited.
func TestSessionsRateLimit(t *testing.T) {
	e := newSessionsEnv(t, 30*time.Minute)
	tok := e.signIn(t, pwID, uaDesktop)
	for i := 1; i <= 30; i++ {
		path := "/sessions/unknown-session-id-0001"
		if i%2 == 0 {
			path = "/sessions/others"
		}
		if w := e.send(t, "DELETE", path, tok, true); w.Code == http.StatusTooManyRequests {
			t.Fatalf("request %d already limited", i)
		}
	}
	w := e.send(t, "DELETE", "/sessions/others", tok, true)
	if w.Code != http.StatusTooManyRequests || w.Header().Get("Retry-After") == "" {
		t.Fatalf("request 31: %d %s", w.Code, w.Body)
	}
	if w := e.send(t, "DELETE", "/sessions/others", e.signIn(t, otherID, uaDesktop), true); w.Code != 200 {
		t.Fatalf("another account: %d", w.Code)
	}
}

// V7.3.1 against real Valkey expiry: a session not used for the idle
// timeout gets 401 and leaves the list.
func TestSessionIdleTimeoutEndsSession(t *testing.T) {
	e := newSessionsEnv(t, 2*time.Second)
	idle := e.signIn(t, pwID, uaDesktop)
	time.Sleep(2500 * time.Millisecond)
	if w := e.send(t, "GET", "", idle, false); w.Code != 401 {
		t.Fatalf("idle session: %d", w.Code)
	}
	fresh := e.signIn(t, pwID, uaPhone)
	if l := listOf(t, e.send(t, "GET", "/sessions", fresh, false)); len(l.Items) != 1 || !l.Items[0].Current {
		t.Fatalf("list after idle: %+v", l)
	}
}
