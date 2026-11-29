package health

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestProbe(t *testing.T) {
	status := http.StatusOK
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(status) }))
	defer srv.Close()
	if err := Probe(context.Background(), srv.URL+"/healthz", time.Second); err != nil {
		t.Fatalf("200: %v", err)
	}
	status = http.StatusServiceUnavailable
	if err := Probe(context.Background(), srv.URL+"/healthz", time.Second); err == nil {
		t.Fatal("503: want an error")
	}
	// A TLS server the default roots do not trust fails: the probe never
	// skips the certificate check.
	tlsSrv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) }))
	defer tlsSrv.Close()
	if err := Probe(context.Background(), tlsSrv.URL+"/healthz", time.Second); err == nil {
		t.Fatal("untrusted certificate: want an error")
	}
}
