package securitytest

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/mailer"
	apihttp "github.com/suppakorn-tae/cre-website/backend/internal/http"
	"github.com/suppakorn-tae/cre-website/backend/internal/platform/log"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/auth"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/session"
	"github.com/suppakorn-tae/cre-website/backend/internal/testutil"
)

// Tests for OWASP ASVS 5.0 Level 2 rows (docs/security/asvs-l2.md). Each
// test names the rows it proves.

// withPassword gives the account a real Argon2id password.
func (e *env) withPassword(t *testing.T, id, password string) {
	t.Helper()
	h, err := auth.HashPassword(password)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.Exec(context.Background(), `UPDATE account SET password_hash = $1 WHERE id = $2`, h, id); err != nil {
		t.Fatal(err)
	}
}

// sessionFrom is the session token a response set, or "".
func sessionFrom(w *httptest.ResponseRecorder) string {
	for _, c := range w.Result().Cookies() {
		if c.Name == session.CookieName && c.MaxAge >= 0 {
			return c.Value
		}
	}
	return ""
}

func (e *env) signedIn(t *testing.T, token string) bool {
	t.Helper()
	c := &http.Cookie{Name: session.CookieName, Value: token} //nolint:gosec // G124: test request cookie, never sent to a browser
	w := e.do(req{method: "GET", path: "/auth/me", cookies: []*http.Cookie{c}})
	return w.Code == http.StatusOK
}

// V6.3.1 (L1) and the anti-automation policy: wrong passwords never lock the
// account. After failures below the rate limit, the right password still
// signs in, and the account stays active.
func TestWrongPasswordsDoNotLockTheAccount(t *testing.T) {
	e := newEnv(t)
	a := testutil.NewAccount(t, e.db)
	e.withPassword(t, a.ID, "Lantern-Harbour-7731")
	body := func(pw string) string { return fmt.Sprintf(`{"email":%q,"password":%q}`, a.Email, pw) }
	for i := range 9 { // RL_LOGIN_EMAIL allows 10 in 15 minutes
		w := e.do(req{method: "POST", path: "/auth/login", csrf: true, origin: origin, body: body("wrong-password"), addr: fmt.Sprintf("192.0.2.%d", i+1)})
		wantStatus(t, w.Code, http.StatusUnauthorized, w.Body.String())
	}
	w := e.do(req{method: "POST", path: "/auth/login", csrf: true, origin: origin, body: body("Lantern-Harbour-7731")})
	wantStatus(t, w.Code, http.StatusOK, w.Body.String())
	var status string
	if err := e.db.QueryRow(context.Background(), `SELECT status FROM account WHERE id = $1`, a.ID).Scan(&status); err != nil {
		t.Fatal(err)
	}
	if status != "active" {
		t.Fatalf("account status %q after failed sign-ins, want active", status)
	}
}

// V7.4.3 and V7.4.1: a password change signs the account out everywhere
// else. The device that made the change keeps a fresh session.
func TestPasswordChangeEndsEveryOtherSession(t *testing.T) {
	e := newEnv(t)
	a := testutil.NewAccount(t, e.db)
	e.withPassword(t, a.ID, "Lantern-Harbour-7731")
	this, _ := e.sess.Issue(a.ID, 1, false)
	other, _ := e.sess.Issue(a.ID, 1, true)
	if !e.signedIn(t, this) || !e.signedIn(t, other) {
		t.Fatal("control: both devices should be signed in")
	}
	w := e.do(req{
		method: "PUT", path: "/account/password", as: &who{Account: a, token: this}, csrf: true, origin: origin,
		body: `{"current_password":"Lantern-Harbour-7731","new_password":"Quiet-Orchard-5520","new_password_confirmation":"Quiet-Orchard-5520"}`,
	})
	wantStatus(t, w.Code, http.StatusNoContent, w.Body.String())
	fresh := sessionFrom(w)
	if fresh == "" {
		t.Fatal("the changing device got no fresh session")
	}
	if e.signedIn(t, other) {
		t.Fatal("the other device is still signed in")
	}
	if e.signedIn(t, this) {
		t.Fatal("the old token of this device still works")
	}
	if !e.signedIn(t, fresh) {
		t.Fatal("the fresh session does not work")
	}
}

// V7.5.1 and V6.2.3: changing the password, deleting the account and unlinking
// Google (linking is in google_test.go, TestGoogleLinkNeedsPassword) need the
// current password, and a wrong one changes nothing.
func TestSensitiveActionsNeedTheCurrentPassword(t *testing.T) {
	e := newEnv(t)
	a := testutil.NewAccount(t, e.db)
	e.withPassword(t, a.ID, "Lantern-Harbour-7731")
	tok, _ := e.sess.Issue(a.ID, 1, false)
	me := &who{Account: a, token: tok}
	hash := func() string {
		var h string
		if err := e.db.QueryRow(context.Background(), `SELECT password_hash FROM account WHERE id = $1`, a.ID).Scan(&h); err != nil {
			t.Fatal(err)
		}
		return h
	}
	before := hash()

	w := e.do(req{
		method: "PUT", path: "/account/password", as: me, csrf: true, origin: origin,
		body: `{"current_password":"not-my-password","new_password":"Quiet-Orchard-5520","new_password_confirmation":"Quiet-Orchard-5520"}`,
	})
	wantStatus(t, w.Code, http.StatusUnprocessableEntity, w.Body.String())
	if !strings.Contains(w.Body.String(), "current_password_incorrect") {
		t.Fatalf("want current_password_incorrect: %s", w.Body)
	}
	for name, body := range map[string]string{"no password": `{}`, "wrong password": `{"current_password":"not-my-password"}`} {
		w := e.do(req{method: "DELETE", path: "/account", as: me, csrf: true, origin: origin, body: body})
		if w.Code != http.StatusUnprocessableEntity {
			t.Errorf("delete with %s: status %d, want 422: %s", name, w.Code, w.Body)
		}
	}
	if hash() != before {
		t.Fatal("the password changed")
	}
	if !e.signedIn(t, tok) {
		t.Fatal("the account was deleted or signed out")
	}

	// Unlinking Google needs the password too (V7.5.1): a stolen session
	// cannot remove the owner's other way in.
	if _, err := e.db.Exec(context.Background(), `UPDATE account SET google_sub = 'g-reauth' WHERE id = $1`, a.ID); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{"no password": `{}`, "wrong password": `{"current_password":"not-my-password"}`} {
		w := e.do(req{method: "DELETE", path: "/account/google", as: me, csrf: true, origin: origin, body: body})
		if w.Code != http.StatusUnprocessableEntity || !strings.Contains(w.Body.String(), "current_password_incorrect") {
			t.Errorf("unlink with %s: status %d, want 422 current_password_incorrect: %s", name, w.Code, w.Body)
		}
	}
	var sub *string
	if err := e.db.QueryRow(context.Background(), `SELECT google_sub FROM account WHERE id = $1`, a.ID).Scan(&sub); err != nil || sub == nil {
		t.Fatalf("google id after the refused unlinks: %v %v", sub, err)
	}
	if !e.signedIn(t, tok) {
		t.Fatal("a refused unlink signed the account out")
	}
	w = e.do(req{
		method: "DELETE", path: "/account/google", as: me, csrf: true, origin: origin,
		body: `{"current_password":"Lantern-Harbour-7731"}`,
	})
	wantStatus(t, w.Code, http.StatusOK, w.Body.String())
}

// V6.2.9: passwords of 64 characters and more are accepted, up to the
// documented 128, at sign-up and at password change.
func TestLongPasswordsAreAccepted(t *testing.T) {
	e := newEnvWith(t, func(d *apihttp.Deps) { d.Mailer = &mailer.Fake{} })
	long := func(n int) string { return strings.Repeat("q", n-4) + "-7Zx" }
	start := func(pw string) int {
		body := fmt.Sprintf(`{"email":%q,"password":%q,"password_confirmation":%q,"retention_accepted":true,"terms_accepted":true}`,
			testutil.NewID()[:8]+"@example.com", pw, pw)
		return e.do(req{method: "POST", path: "/auth/register/start", csrf: true, origin: origin, body: body}).Code
	}
	for _, n := range []int{64, 100, 128} {
		if got := start(long(n)); got != http.StatusOK {
			t.Errorf("sign-up with a %d-character password: status %d, want 200", n, got)
		}
	}
	if got := start(long(129)); got != http.StatusUnprocessableEntity {
		t.Errorf("sign-up with 129 characters: status %d, want 422", got)
	}

	a := testutil.NewAccount(t, e.db)
	e.withPassword(t, a.ID, "Lantern-Harbour-7731")
	tok, _ := e.sess.Issue(a.ID, 1, false)
	next := long(128)
	w := e.do(req{
		method: "PUT", path: "/account/password", as: &who{Account: a, token: tok}, csrf: true, origin: origin,
		body: fmt.Sprintf(`{"current_password":"Lantern-Harbour-7731","new_password":%q,"new_password_confirmation":%q}`, next, next),
	})
	wantStatus(t, w.Code, http.StatusNoContent, w.Body.String())
}

// syncBuffer is a log sink that the api's goroutines can share.
type syncBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *syncBuffer) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(p)
}

func (s *syncBuffer) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.String()
}

var sixDigits = regexp.MustCompile(`\b\d{6}\b`)

// lastCode waits for the n-th e-mail and returns the code in it.
func lastCode(t *testing.T, m *mailer.Fake, n int) string {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if sent := m.Sent(); len(sent) >= n {
			if c := sixDigits.FindString(sent[n-1].Body); c != "" {
				return c
			}
			t.Fatalf("e-mail %d has no code: %q", n, sent[n-1].Body)
		}
	}
	t.Fatalf("e-mail %d never sent", n)
	return ""
}

// V16.2.5, V16.3.1 and V14.1.2: a full sign-up, sign-in, password change,
// reset and log out, with every log line at debug level. The logs record each
// authentication request with its outcome, but never an e-mail address, a
// password, a one-time code, a session token or the CSRF token.
func TestLogsCarryNoSecretsOrPersonalData(t *testing.T) {
	logs := &syncBuffer{}
	logger := log.New(logs, "debug")
	prev := slog.Default()
	slog.SetDefault(logger) // handlers that log through slog's default
	t.Cleanup(func() { slog.SetDefault(prev) })
	mail := &mailer.Fake{}
	e := newEnvWith(t, func(d *apihttp.Deps) { d.Logger = logger; d.Mailer = mail })

	email := "log-check-" + testutil.NewID()[:8] + "@example.com"
	pw1, pw2, pw3 := "Lantern-Harbour-7731", "Quiet-Orchard-5520", "Velvet-Comet-9083" //nolint:gosec // G101: test passwords
	secrets := []string{email, strings.SplitN(email, "@", 2)[0], pw1, pw2, pw3, csrfToken}
	post := func(method, path, body, token string) *httptest.ResponseRecorder {
		t.Helper()
		r := req{method: method, path: path, csrf: true, origin: origin, body: body}
		if token != "" {
			r.cookies = []*http.Cookie{{Name: session.CookieName, Value: token}} //nolint:gosec // G124: test request cookie, never sent to a browser
		}
		return e.do(r)
	}
	step := func(name string, w *httptest.ResponseRecorder, want int) {
		t.Helper()
		if w.Code != want {
			t.Fatalf("%s: status %d, want %d: %s", name, w.Code, want, w.Body)
		}
		if tok := sessionFrom(w); tok != "" {
			secrets = append(secrets, tok)
		}
	}

	step("sign-up", post("POST", "/auth/register/start", fmt.Sprintf(
		`{"email":%q,"password":%q,"password_confirmation":%q,"retention_accepted":true,"terms_accepted":true}`,
		email, pw1, pw1), ""), http.StatusOK)
	code := lastCode(t, mail, 1)
	wrong := "000000"
	if code == wrong {
		wrong = "111111"
	}
	step("wrong sign-up code", post("POST", "/auth/register/verify", fmt.Sprintf(`{"email":%q,"otp":%q}`, email, wrong), ""), http.StatusUnprocessableEntity)
	step("sign-up code", post("POST", "/auth/register/verify", fmt.Sprintf(`{"email":%q,"otp":%q}`, email, code), ""), http.StatusCreated)
	step("wrong password", post("POST", "/auth/login", fmt.Sprintf(`{"email":%q,"password":"wrong-password"}`, email), ""), http.StatusUnauthorized)
	login := post("POST", "/auth/login", fmt.Sprintf(`{"email":%q,"password":%q}`, email, pw1), "")
	step("sign-in", login, http.StatusOK)
	step("password change", post("PUT", "/account/password", fmt.Sprintf(
		`{"current_password":%q,"new_password":%q,"new_password_confirmation":%q}`, pw1, pw2, pw2), sessionFrom(login)), http.StatusNoContent)
	step("forgot", post("POST", "/auth/password/forgot", fmt.Sprintf(`{"email":%q}`, email), ""), http.StatusOK)
	reset := lastCode(t, mail, 2)
	step("reset", post("POST", "/auth/password/reset", fmt.Sprintf(
		`{"email":%q,"otp":%q,"new_password":%q,"new_password_confirmation":%q}`, email, reset, pw3, pw3), ""), http.StatusNoContent)
	final := post("POST", "/auth/login", fmt.Sprintf(`{"email":%q,"password":%q}`, email, pw3), "")
	step("sign-in after reset", final, http.StatusOK)
	step("log out", post("POST", "/auth/logout", "", sessionFrom(final)), http.StatusNoContent)

	out := logs.String()
	// Control: the log is there and records the outcome of each attempt.
	for _, want := range []string{
		`"path":"/api/v1/auth/login","status":401`,
		`"path":"/api/v1/auth/login","status":200`,
		`"path":"/api/v1/auth/register/verify","status":422`,
		`"client_ip":"198.51.100.7"`,
		`"request_id":"`,
	} {
		if !strings.Contains(out, want) {
			t.Errorf("log lacks %s", want)
		}
	}
	for _, s := range secrets {
		if strings.Contains(out, s) {
			t.Errorf("log contains a secret or personal value %q", s)
		}
	}
	for _, c := range []string{code, reset} {
		if regexp.MustCompile(`(^|[^0-9])` + c + `([^0-9]|$)`).MatchString(out) {
			t.Errorf("log contains the one-time code %s", c)
		}
	}
}

// fileStore serves one report file.
type fileStore struct{ key string }

func (s fileStore) Get(_ context.Context, key string) (io.ReadCloser, error) {
	if key != s.key {
		return nil, errors.New("no file")
	}
	return io.NopCloser(strings.NewReader("%PDF-1.7 test")), nil
}

// V5.4.1, V5.4.2, V4.1.1 and V8.2.2: a finished report downloads only for
// its owner, as an attachment with a fixed type and a file name the server
// builds and encodes; the request cannot choose the name.
func TestReportDownloadHeadersAndAccess(t *testing.T) {
	jobID := testutil.NewID()
	e := newEnvWith(t, func(d *apihttp.Deps) { d.FileStore = fileStore{key: "reports/" + jobID + ".pdf"} })
	p := testutil.NewProject(t, e.db, e.alice.ID)
	v := testutil.NewVersionWithSnapshot(t, e.db, p.ID)
	ctx := context.Background()
	if _, err := e.db.Exec(ctx, `
		INSERT INTO job (id, kind, requested_by, status, object_key, started_at, finished_at)
		VALUES ($1, 'report', $2, 'done', $3, now(), now())`,
		jobID, e.alice.ID, "reports/"+jobID+".pdf"); err != nil {
		t.Fatal(err)
	}
	if _, err := e.db.Exec(ctx, `INSERT INTO report_job (job_id, version_id, submission_no) VALUES ($1, $2, 1)`, jobID, v.ID); err != nil {
		t.Fatal(err)
	}
	path := "/reports/" + jobID + "/download"

	w := e.do(req{method: "GET", path: path + "?filename=../../evil.html", as: &e.alice})
	wantStatus(t, w.Code, http.StatusOK, w.Body.String())
	if got := w.Header().Get("Content-Type"); got != "application/pdf" {
		t.Errorf("Content-Type %q, want application/pdf", got)
	}
	want := fmt.Sprintf(`attachment; filename=report-%s-v1.pdf`, p.Nickname)
	if got := w.Header().Get("Content-Disposition"); got != want {
		t.Errorf("Content-Disposition %q, want %q", got, want)
	}
	for name, c := range map[string]*who{"other user": &e.bob, "admin": &e.admin} {
		if w := e.do(req{method: "GET", path: path, as: c}); w.Code != http.StatusNotFound {
			t.Errorf("%s: status %d, want 404", name, w.Code)
		}
	}
	if w := e.do(req{method: "GET", path: path}); w.Code != http.StatusUnauthorized {
		t.Errorf("no session: status %d, want 401", w.Code)
	}
}

// V15.3.3, V8.2.3 and V8.1.2: a request cannot set fields its operation does
// not own. Extra fields for the role, status, e-mail or owner are refused or
// ignored, and the stored row keeps its values.
func TestMassAssignmentChangesNothingElse(t *testing.T) {
	e := newEnv(t)
	f := e.newFixture(t)
	ctx := context.Background()

	w := e.do(req{
		method: "PATCH", path: "/account", as: &e.alice, csrf: true, origin: origin,
		body: `{"organisation":"ACME","role":"admin","status":"deactivated","email":"x@evil.example","pseudonym":"root"}`,
	})
	if w.Code >= 500 {
		t.Fatalf("PATCH /account: %d %s", w.Code, w.Body)
	}
	var role, status, email, pseudonym string
	if err := e.db.QueryRow(ctx, `SELECT role::text, status::text, email, pseudonym FROM account WHERE id = $1`, e.alice.ID).
		Scan(&role, &status, &email, &pseudonym); err != nil {
		t.Fatal(err)
	}
	if role != "user" || status != "active" || email != e.alice.Email || pseudonym != e.alice.Pseudonym {
		t.Fatalf("account fields changed: role %q status %q email %q pseudonym %q", role, status, email, pseudonym)
	}

	w = e.do(req{
		method: "PATCH", path: "/projects/" + f.project.ID, as: &e.alice, csrf: true, origin: origin,
		body: `{"name":"renamed","owner_id":"` + e.bob.ID + `","deleted_at":"2026-01-01T00:00:00Z"}`,
	})
	if w.Code >= 500 {
		t.Fatalf("PATCH /projects: %d %s", w.Code, w.Body)
	}
	var owner string
	var deleted bool
	if err := e.db.QueryRow(ctx, `SELECT owner_id::text, deleted_at IS NOT NULL FROM project WHERE id = $1`, f.project.ID).
		Scan(&owner, &deleted); err != nil {
		t.Fatal(err)
	}
	if owner != e.alice.ID || deleted {
		t.Fatalf("project fields changed: owner %s deleted %v", owner, deleted)
	}
}
