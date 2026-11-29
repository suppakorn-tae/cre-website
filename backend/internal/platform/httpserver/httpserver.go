// Package httpserver runs an http.Server until its context ends, then drains it.
package httpserver

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"time"
)

// Serve serves srv on ln until ctx is cancelled (e.g. SIGTERM). It then calls
// onDrain (optional, e.g. to fail /readyz) and lets in-flight requests finish
// for at most drain before closing connections.
func Serve(ctx context.Context, srv *http.Server, ln net.Listener, drain time.Duration, log *slog.Logger, onDrain func()) error {
	errc := make(chan error, 1)
	go func() {
		log.Info("http server listening", "addr", ln.Addr().String())
		errc <- srv.Serve(ln)
	}()
	select {
	case err := <-errc:
		return err
	case <-ctx.Done():
	}
	if onDrain != nil {
		onDrain()
	}
	log.Info("shutdown started", "drain", drain.String())
	sctx, cancel := context.WithTimeout(context.Background(), drain)
	defer cancel()
	if err := srv.Shutdown(sctx); err != nil {
		_ = srv.Close()
		return err
	}
	if err := <-errc; err != nil && !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	log.Info("shutdown complete")
	return nil
}

// ListenAndServe binds srv.Addr and calls Serve. With srv.TLSConfig set (see
// TLSConfig) the listener speaks only TLS: a plain HTTP request is refused.
func ListenAndServe(ctx context.Context, srv *http.Server, drain time.Duration, log *slog.Logger, onDrain func()) error {
	ln, err := net.Listen("tcp", srv.Addr)
	if err != nil {
		return err
	}
	if srv.TLSConfig != nil {
		ln = tls.NewListener(ln, srv.TLSConfig)
	}
	return Serve(ctx, srv, ln, drain, log, onDrain)
}

// TLSConfig loads a certificate and key in PEM form for a TLS listener:
// TLS 1.2 or newer, HTTP/1.1 only (Caddy and the web app are the clients).
func TLSConfig(certFile, keyFile string) (*tls.Config, error) {
	cert, err := tls.LoadX509KeyPair(certFile, keyFile)
	if err != nil {
		return nil, fmt.Errorf("httpserver: load tls key pair: %w", err)
	}
	return &tls.Config{
		Certificates: []tls.Certificate{cert},
		MinVersion:   tls.VersionTLS12,
		NextProtos:   []string{"http/1.1"},
	}, nil
}
