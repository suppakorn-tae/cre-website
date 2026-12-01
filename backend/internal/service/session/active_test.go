package session

import (
	"context"
	"strings"
	"testing"
	"time"
)

func TestCountActiveCountsAccountsUsedInTheWindow(t *testing.T) {
	svc, _, clk := regSetup(t)
	ctx := context.Background()
	begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	begin(t, svc, "a1", false, uaSafariIOS, "203.0.113.8") // two devices, one account
	b := begin(t, svc, "b2", false, uaFirefoxLin, "198.51.100.4")

	// 20 minutes on, only b2 makes a request.
	clk.t = clk.t.Add(20 * time.Minute)
	if _, err := svc.Authenticate(ctx, b); err != nil {
		t.Fatal(err)
	}
	since := clk.t.Add(-15 * time.Minute)
	if n, err := svc.CountActive(ctx, []string{"a1", "b2", "c3"}, since); err != nil || n != 1 {
		t.Fatalf("CountActive = %d, %v; want 1 (b2 only)", n, err)
	}
	// A wider window counts both accounts once each.
	if n, _ := svc.CountActive(ctx, []string{"a1", "b2"}, clk.t.Add(-time.Hour)); n != 2 {
		t.Fatalf("wide window = %d, want 2", n)
	}
	// An account that is not asked about is not counted.
	if n, _ := svc.CountActive(ctx, []string{"a1"}, since); n != 0 {
		t.Fatalf("a1 alone = %d, want 0", n)
	}
	// After the idle timeout the live keys are gone: nobody is active.
	clk.t = clk.t.Add(31 * time.Minute)
	if n, _ := svc.CountActive(ctx, []string{"a1", "b2"}, clk.t.Add(-time.Hour)); n != 0 {
		t.Fatalf("after idle = %d, want 0", n)
	}
}

func TestCountActiveWithoutRegistryIsZero(t *testing.T) {
	svc, err := New(Config{Secret: []byte(strings.Repeat("k", 32))}, &fakeStore{}, &fakeCache{m: map[string][]byte{}})
	if err != nil {
		t.Fatal(err)
	}
	if n, err := svc.CountActive(context.Background(), []string{"a1"}, time.Now()); err != nil || n != 0 {
		t.Fatalf("CountActive = %d, %v; want 0", n, err)
	}
}

func TestCountActiveRegistryDown(t *testing.T) {
	svc, cache, _ := regSetup(t)
	begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	cache.mgetErr = context.DeadlineExceeded
	if _, err := svc.CountActive(context.Background(), []string{"a1"}, time.Time{}); err == nil {
		t.Fatal("a registry failure must be an error, not 0")
	}
}
