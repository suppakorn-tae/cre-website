package pdf_test

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/pdf"
	"github.com/suppakorn-tae/cre-website/backend/internal/config"
)

func fastClient(url string, opts ...pdf.Option) *pdf.Client {
	return pdf.New(url, append([]pdf.Option{pdf.WithRetryDelay(time.Millisecond)}, opts...)...)
}

// The worker config checks that two attempts fit in the job limit using its
// own copy of the retry pause.
func TestRetryDelayMatchesConfig(t *testing.T) {
	if pdf.RetryDelay != config.PDFRetryDelay {
		t.Fatalf("pdf.RetryDelay %s != config.PDFRetryDelay %s", pdf.RetryDelay, config.PDFRetryDelay)
	}
}

func TestDefaultTimeoutIsPastGotenbergs(t *testing.T) {
	if pdf.DefaultTimeout <= 90*time.Second {
		t.Fatalf("DefaultTimeout %s must exceed the Gotenberg render limit of 90s", pdf.DefaultTimeout)
	}
}

func TestRenderSendsHTMLAssetsAndLayout(t *testing.T) {
	gotFiles := map[string]string{}
	gotFields := map[string]string{}
	var gotPath string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		if err := r.ParseMultipartForm(1 << 20); err != nil { //nolint:gosec // G120: test server, small fixed payload
			t.Errorf("parse form: %v", err)
		}
		for k, v := range r.MultipartForm.Value {
			gotFields[k] = v[0]
		}
		for _, fh := range r.MultipartForm.File["files"] {
			f, _ := fh.Open()
			b, _ := io.ReadAll(f)
			gotFiles[fh.Filename] = string(b)
		}
		_, _ = w.Write([]byte("%PDF-fake"))
	}))
	defer srv.Close()

	out, err := fastClient(srv.URL+"/").Render(context.Background(),
		[]byte("<html>สวัสดี</html>"),
		map[string][]byte{"style.css": []byte("body{}"), "f.ttf": {1, 2, 3}},
		pdf.Options{})
	if err != nil {
		t.Fatal(err)
	}
	if string(out) != "%PDF-fake" {
		t.Fatalf("unexpected output %q", out)
	}
	if gotPath != "/forms/chromium/convert/html" {
		t.Errorf("path = %q", gotPath)
	}
	if gotFiles["index.html"] != "<html>สวัสดี</html>" || gotFiles["style.css"] != "body{}" || len(gotFiles["f.ttf"]) != 3 {
		t.Errorf("files = %v", gotFiles)
	}
	want := map[string]string{
		"paperWidth":        "8.2677",
		"paperHeight":       "11.6929",
		"marginTop":         "0.5906",
		"printBackground":   "true",
		"landscape":         "false",
		"preferCssPageSize": "false",
		"waitForExpression": "document.fonts.status === 'loaded'",
	}
	for k, v := range want {
		if gotFields[k] != v {
			t.Errorf("field %s = %q, want %q", k, gotFields[k], v)
		}
	}
}

func TestRenderRetriesOnceOn5xx(t *testing.T) {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if calls.Add(1) == 1 {
			http.Error(w, "boom", http.StatusServiceUnavailable)
			return
		}
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	out, err := fastClient(srv.URL).Render(context.Background(), []byte("<p>x</p>"), nil, pdf.Options{})
	if err != nil || string(out) != "ok" {
		t.Fatalf("out=%q err=%v", out, err)
	}
	if calls.Load() != 2 {
		t.Errorf("calls = %d, want 2", calls.Load())
	}
}

func TestRenderGivesUpAfterOneRetry(t *testing.T) {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls.Add(1)
		http.Error(w, "boom", http.StatusInternalServerError)
	}))
	defer srv.Close()

	_, err := fastClient(srv.URL).Render(context.Background(), []byte("<p>x</p>"), nil, pdf.Options{})
	if !errors.Is(err, pdf.ErrRender) {
		t.Fatalf("err = %v", err)
	}
	if calls.Load() != 2 {
		t.Errorf("calls = %d, want 2", calls.Load())
	}
}

func TestRenderDoesNotRetry4xx(t *testing.T) {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls.Add(1)
		http.Error(w, "bad", http.StatusBadRequest)
	}))
	defer srv.Close()

	_, err := fastClient(srv.URL).Render(context.Background(), []byte("<p>x</p>"), nil, pdf.Options{})
	if !errors.Is(err, pdf.ErrRender) {
		t.Fatalf("err = %v", err)
	}
	if calls.Load() != 1 {
		t.Errorf("calls = %d, want 1", calls.Load())
	}
}

func TestRenderTimesOut(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-time.After(2 * time.Second):
		}
	}))
	defer srv.Close()

	start := time.Now()
	_, err := fastClient(srv.URL, pdf.WithTimeout(50*time.Millisecond)).
		Render(context.Background(), []byte("<p>x</p>"), nil, pdf.Options{})
	if err == nil {
		t.Fatal("want timeout error")
	}
	if time.Since(start) > time.Second {
		t.Errorf("took %v", time.Since(start))
	}
}

func TestRenderRejectsBadInput(t *testing.T) {
	c := fastClient("http://127.0.0.1:1")
	cases := map[string]struct {
		html   []byte
		assets map[string][]byte
	}{
		"empty html":     {nil, nil},
		"reserved name":  {[]byte("x"), map[string][]byte{"index.html": nil}},
		"path in name":   {[]byte("x"), map[string][]byte{"../a.css": nil}},
		"empty filename": {[]byte("x"), map[string][]byte{"": nil}},
	}
	for name, tc := range cases {
		if _, err := c.Render(context.Background(), tc.html, tc.assets, pdf.Options{}); err == nil {
			t.Errorf("%s: want error", name)
		}
	}
}

func TestReady(t *testing.T) {
	status := http.StatusOK
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/health" {
			t.Errorf("path = %s", r.URL.Path)
		}
		w.WriteHeader(status)
	}))
	c := fastClient(srv.URL)
	if err := c.Ready(context.Background()); err != nil {
		t.Fatalf("ready: %v", err)
	}
	status = http.StatusServiceUnavailable
	if err := c.Ready(context.Background()); err == nil {
		t.Fatal("want error on 503")
	}
	srv.Close()
	if err := c.Ready(context.Background()); err == nil {
		t.Fatal("want error when unreachable")
	}
}

// A redirect from Gotenberg is not followed (ASVS V15.3.2): the render
// fails and the other server never sees the request.
func TestRenderDoesNotFollowRedirects(t *testing.T) {
	var elsewhere atomic.Int32
	other := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		elsewhere.Add(1)
		_, _ = w.Write([]byte("%PDF-1.7"))
	}))
	defer other.Close()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, other.URL, http.StatusTemporaryRedirect)
	}))
	defer srv.Close()

	_, err := fastClient(srv.URL).Render(context.Background(), []byte("<p>x</p>"), nil, pdf.Options{})
	if !errors.Is(err, pdf.ErrRender) {
		t.Fatalf("err = %v, want ErrRender", err)
	}
	if elsewhere.Load() != 0 {
		t.Fatal("the redirect was followed")
	}
}

// With WithBasicAuth every request, render and health check, carries the
// credentials; without it none does (ASVS V13.2.1).
func TestBasicAuth(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		u, p, ok := r.BasicAuth()
		if !ok || u != "worker" || p != "s3cret" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		_, _ = w.Write([]byte("%PDF-1.7"))
	}))
	defer srv.Close()

	c := fastClient(srv.URL, pdf.WithBasicAuth("worker", "s3cret"))
	if _, err := c.Render(context.Background(), []byte("<p>x</p>"), nil, pdf.Options{}); err != nil {
		t.Fatalf("render with auth: %v", err)
	}
	if err := c.Ready(context.Background()); err != nil {
		t.Fatalf("ready with auth: %v", err)
	}
	_, err := fastClient(srv.URL).Render(context.Background(), []byte("<p>x</p>"), nil, pdf.Options{})
	if !errors.Is(err, pdf.ErrRender) {
		t.Fatalf("render without auth: err = %v, want ErrRender", err)
	}
	if err := fastClient(srv.URL, pdf.WithBasicAuth("worker", "wrong")).Ready(context.Background()); err == nil {
		t.Fatal("ready with a wrong password: want an error")
	}
}
