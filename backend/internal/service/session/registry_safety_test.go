package session

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// Register writes the live key before the registry entry. List prunes an
// entry whose live key is missing, so a List that runs between the two
// writes (another sign-in, an open devices page) must already find the key
// and keep the entry.
func TestRegisterWritesTheLiveKeyBeforeTheEntry(t *testing.T) {
	svc, cache, _ := regSetup(t)
	ctx := context.Background()
	atEntryWrite := 0
	cache.beforeHS = func() {
		// A request of the same account lists just before the entry is
		// written; the live key must exist by then.
		atEntryWrite = cache.liveWrites
	}
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	if atEntryWrite != 1 {
		t.Fatalf("live key writes before the entry write: %d, want 1", atEntryWrite)
	}
	p, err := svc.Authenticate(ctx, tok)
	if err != nil {
		t.Fatal(err)
	}
	list, err := svc.List(ctx, "a1")
	if err != nil || len(list) != 1 || list[0].ID != p.SessionID {
		t.Fatalf("the new session is not listed: %+v, %v", list, err)
	}
}

// The fix is in the write order, not a lenient prune: an entry whose live
// key is gone (idle, or ended) is still removed.
func TestListStillPrunesAnEntryWithoutALiveKey(t *testing.T) {
	svc, cache, _ := regSetup(t)
	ctx := context.Background()
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	p, _ := svc.Authenticate(ctx, tok)
	_ = cache.Del(ctx, liveKey(p.SessionID))
	if list, _ := svc.List(ctx, "a1"); len(list) != 0 {
		t.Fatalf("list: %+v", list)
	}
}

// Fail closed: with the registry unreachable, Authenticate returns an
// error that is none of the 401 reasons (the middleware answers 500), and
// never a principal.
func TestAuthenticateFailsClosedWhenTheRegistryIsDown(t *testing.T) {
	svc, cache, _ := regSetup(t)
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	cache.mgetErr = errors.New("valkey down")
	p, err := svc.Authenticate(context.Background(), tok)
	if err == nil || p.AccountID != "" {
		t.Fatalf("authenticated with the registry down: %+v, %v", p, err)
	}
	for _, e := range []error{ErrInvalidToken, ErrExpired, ErrRevoked, ErrIdle} {
		if errors.Is(err, e) {
			t.Fatalf("a registry failure must not look like a 401 (%v): %v", e, err)
		}
	}
}

// A sign-in whose registration fails sets no cookie, and the token does not
// work.
func TestFailedRegisterSetsNoCookie(t *testing.T) {
	svc, cache, _ := regSetup(t)
	cache.setErr = errors.New("valkey down")
	tok, exp := svc.Issue("a1", 1, false)
	w := httptest.NewRecorder()
	err := svc.Begin(context.Background(), w, tok, exp, false, Device{UserAgent: uaChromeWin, IP: "203.0.113.7"})
	if err == nil {
		t.Fatal("Begin succeeded without a registered session")
	}
	if c := w.Result().Cookies(); len(c) != 0 {
		t.Fatalf("cookie set after a failed registration: %v", c)
	}
	cache.setErr = nil
	if _, err := svc.Authenticate(context.Background(), tok); !errors.Is(err, ErrIdle) {
		t.Fatalf("unregistered token: %v", err)
	}
}

// What is stored is the browser and OS family and the network prefix. The
// raw User-Agent and the full address are in no key and no value.
func TestRegistryHoldsNoRawUserAgentOrFullIP(t *testing.T) {
	svc, cache, _ := regSetup(t)
	const ip = "203.0.113.77"
	const ip6 = "2001:db8:1234:5678:9abc:def0:1234:5678"
	begin(t, svc, "a1", false, uaChromeWin, ip)
	begin(t, svc, "a1", true, uaSafariIOS, ip6)
	entries := cache.h[registryKey("a1")]
	if len(entries) != 2 {
		t.Fatalf("registry: %v", cache.h)
	}
	var stored []string
	for k, v := range cache.m {
		stored = append(stored, k, string(v))
	}
	for k, h := range cache.h {
		stored = append(stored, k)
		for f, v := range h {
			stored = append(stored, f, string(v))
		}
	}
	for _, s := range stored {
		for _, bad := range []string{
			"203.0.113.77", "9abc:def0", "1234:5678", // the full addresses and their host parts
			"Mozilla", "AppleWebKit", "Windows NT", "iPhone", "Chrome/131", // the raw User-Agent
		} {
			if strings.Contains(s, bad) {
				t.Fatalf("%q is stored in %q", bad, s)
			}
		}
	}
	nets := map[string]bool{}
	for _, raw := range entries {
		var e entry
		if err := json.Unmarshal(raw, &e); err != nil {
			t.Fatal(err)
		}
		nets[e.Network] = true
	}
	if !nets["203.0.113.0/24"] || !nets["2001:db8:1234::/48"] {
		t.Fatalf("networks: %v", nets)
	}
}

// SET XX at service level: a request that passed the live check and is
// about to move the idle deadline loses the race with a sign-out from
// another device. The touch must not bring the ended session back.
func TestTouchDoesNotResurrectASessionEndedMeanwhile(t *testing.T) {
	svc, cache, clk := regSetup(t)
	ctx := context.Background()
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	other := begin(t, svc, "a1", false, uaSafariIOS, "203.0.113.8")
	pt, _ := svc.Authenticate(ctx, tok)
	clk.t = clk.t.Add(5 * time.Minute) // past TouchEvery, so Authenticate touches
	cache.afterMGet = func() {
		// Between checkLive and touch another device ends this session.
		if err := svc.End(ctx, "a1", pt.SessionID); err != nil {
			t.Errorf("end: %v", err)
		}
	}
	// This request was already past the live check, so it may be served.
	_, _ = svc.Authenticate(ctx, tok)
	if cache.afterMGet != nil {
		t.Fatal("the interleaved sign-out never ran")
	}
	if _, err := cache.Get(ctx, liveKey(pt.SessionID)); err == nil {
		t.Fatal("touch recreated the live key of an ended session")
	}
	if _, err := svc.Authenticate(ctx, tok); !errors.Is(err, ErrIdle) {
		t.Fatalf("ended session after the race: %v", err)
	}
	if _, err := svc.Authenticate(ctx, other); err != nil {
		t.Fatalf("the other session must stay: %v", err)
	}
}

// A failed touch write is logged (the error only, no token, key or
// address), and the request is still served.
func TestFailedTouchIsLoggedWithoutSecrets(t *testing.T) {
	svc, cache, clk := regSetup(t)
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	var buf bytes.Buffer
	old := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&buf, nil)))
	t.Cleanup(func() { slog.SetDefault(old) })
	clk.t = clk.t.Add(5 * time.Minute)
	cache.setXXErr = errors.New("OOM command not allowed")
	if _, err := svc.Authenticate(context.Background(), tok); err != nil {
		t.Fatalf("a failed touch must not fail the request: %v", err)
	}
	out := buf.String()
	if !strings.Contains(out, "could not move the idle deadline") || !strings.Contains(out, "OOM") {
		t.Fatalf("no warning logged: %q", out)
	}
	for _, secret := range []string{tok, "203.0.113", "Mozilla", "session:live"} {
		if strings.Contains(out, secret) {
			t.Fatalf("log line carries %q: %q", secret, out)
		}
	}
}

// An account keeps at most MaxDevices sessions: a sign-in over the limit
// ends the one signed in longest ago, never the new one.
func TestOldestSessionEndsPastTheDeviceLimit(t *testing.T) {
	svc, cache, clk := regSetup(t)
	ctx := context.Background()
	var toks []string
	for i := range MaxDevices {
		toks = append(toks, begin(t, svc, "a1", false, uaChromeWin, fmt.Sprintf("203.0.113.%d", i+1)))
		clk.t = clk.t.Add(time.Second)
	}
	if list, _ := svc.List(ctx, "a1"); len(list) != MaxDevices {
		t.Fatalf("at the limit: %d", len(list))
	}
	newest := begin(t, svc, "a1", false, uaSafariIOS, "198.51.100.1")
	if list, _ := svc.List(ctx, "a1"); len(list) != MaxDevices {
		t.Fatalf("after the extra sign-in: %d, want %d", len(list), MaxDevices)
	}
	if _, err := svc.Authenticate(ctx, toks[0]); !errors.Is(err, ErrIdle) {
		t.Fatalf("the oldest session must end: %v", err)
	}
	for _, tok := range append(toks[1:], newest) {
		if _, err := svc.Authenticate(ctx, tok); err != nil {
			t.Fatalf("a newer session ended: %v", err)
		}
	}
	if n := len(cache.h[registryKey("a1")]); n != MaxDevices {
		t.Fatalf("hash size: %d", n)
	}
	// Another account is not affected by the limit.
	begin(t, svc, "b2", false, uaFirefoxLin, "198.51.100.2")
	if l, _ := svc.List(ctx, "b2"); len(l) != 1 {
		t.Fatalf("other account: %+v", l)
	}
}
