package middleware

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/suppakorn-tae/cre-website/backend/internal/platform/log"
)

func TestRecovererReturnsEnvelope(t *testing.T) {
	var buf bytes.Buffer
	l := log.New(&buf, "info")
	h := RequestID(Recoverer(l)(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") })))
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("GET", "/", nil))
	if rec.Code != 500 || !strings.Contains(rec.Body.String(), `"internal_error"`) {
		t.Fatalf("got %d %s", rec.Code, rec.Body)
	}
	if strings.Contains(rec.Body.String(), "boom") || !strings.Contains(buf.String(), "boom") {
		t.Fatal("panic must be logged, not returned")
	}
}

func TestTimeoutReturns504(t *testing.T) {
	h := Timeout(20 * time.Millisecond)(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		<-r.Context().Done()
	}))
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("GET", "/", nil))
	if rec.Code != http.StatusGatewayTimeout {
		t.Fatalf("got %d", rec.Code)
	}
}

func TestWriteErrorShape(t *testing.T) {
	rec := httptest.NewRecorder()
	r := httptest.NewRequest("GET", "/", nil).WithContext(log.WithRequestID(context.Background(), "rid"))
	WriteError(rec, r, 400, "bad_request", "Bad")
	want := `{"error":{"code":"bad_request","message":"Bad","request_id":"rid"}}` + "\n"
	if rec.Body.String() != want || rec.Header().Get("Content-Type") != "application/json" {
		t.Fatalf("got %q", rec.Body)
	}
}

// The request line says when, from where, what and how it ended, and names
// the account once SetLogAccount ran (ASVS V16.2.1).
func TestLoggerNamesTheAccount(t *testing.T) {
	var buf bytes.Buffer
	l := log.New(&buf, "info")
	h := RequestID(Logger(l)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/me" {
			SetLogAccount(r.Context(), "0193a5c2-7b1e-4c3a-9d4f-2a6b8e1f5c70")
		}
		w.WriteHeader(http.StatusNoContent)
	})))
	for _, p := range []string{"/me", "/public"} {
		h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", p, nil))
	}
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) != 2 {
		t.Fatalf("want 2 lines, got %q", buf.String())
	}
	for _, want := range []string{`"time":"`, `"request_id":"`, `"method":"GET"`, `"path":"/me"`, `"status":204`, `"account_id":"0193a5c2-7b1e-4c3a-9d4f-2a6b8e1f5c70"`} {
		if !strings.Contains(lines[0], want) {
			t.Errorf("line %s lacks %s", lines[0], want)
		}
	}
	if strings.Contains(lines[1], "account_id") {
		t.Errorf("anonymous request names an account: %s", lines[1])
	}
}

// SetLogAccount outside Logger does nothing (handler tests, workers).
func TestSetLogAccountWithoutLogger(_ *testing.T) {
	SetLogAccount(context.Background(), "x")
}
