package session

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"testing"
	"time"
)

// Sessions signed in in the same second: the cap ends the one used least
// recently, the same way every time.
func TestDeviceLimitBreaksTiesByLastUse(t *testing.T) {
	svc, _, clk := regSetup(t)
	ctx := context.Background()
	var toks []string
	for i := range MaxDevices { // all in one second
		toks = append(toks, begin(t, svc, "a1", false, uaChromeWin, fmt.Sprintf("203.0.113.%d", i+1)))
	}
	clk.t = clk.t.Add(5 * time.Minute)
	const idle = 7
	for i, tok := range toks { // every session but one is used
		if i != idle {
			if _, err := svc.Authenticate(ctx, tok); err != nil {
				t.Fatal(err)
			}
		}
	}
	begin(t, svc, "a1", false, uaSafariIOS, "198.51.100.1")
	if _, err := svc.Authenticate(ctx, toks[idle]); !errors.Is(err, ErrIdle) {
		t.Fatalf("the session used least recently must end: %v", err)
	}
	for i, tok := range toks {
		if i == idle {
			continue
		}
		if _, err := svc.Authenticate(ctx, tok); err != nil {
			t.Fatalf("session %d ended: %v", i, err)
		}
	}
}

// A request whose client went away is not a fault of the registry: no
// warning for a failed touch.
func TestCanceledRequestLogsNoTouchWarning(t *testing.T) {
	svc, cache, clk := regSetup(t)
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	var buf bytes.Buffer
	old := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&buf, nil)))
	t.Cleanup(func() { slog.SetDefault(old) })
	clk.t = clk.t.Add(5 * time.Minute)
	cache.setXXErr = context.Canceled
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := svc.Authenticate(ctx, tok); err != nil {
		t.Fatal(err)
	}
	if buf.Len() != 0 {
		t.Fatalf("logged for a canceled request: %q", buf.String())
	}
}
