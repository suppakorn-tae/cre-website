package session

import (
	"context"
	"errors"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/valkey"
)

// regCache adds the Registry operations to fakeCache, with expiry on the
// fake clock. It counts writes to live keys.
type regCache struct {
	fakeCache
	h          map[string]map[string][]byte
	liveWrites int

	// Fault and interleaving hooks, all optional.
	mgetErr   error  // MGet fails (the registry is unreachable)
	setErr    error  // Set of a live key fails
	setXXErr  error  // SetXX fails
	afterMGet func() // runs once after MGet has read its values (a request in between)
	beforeHS  func() // runs at the start of HSet
}

var _ valkey.Registry = (*regCache)(nil)

func (c *regCache) Set(ctx context.Context, k string, v []byte, d time.Duration) error {
	if strings.HasPrefix(k, "session:live:") {
		if c.setErr != nil {
			return c.setErr
		}
		c.liveWrites++
	}
	return c.fakeCache.Set(ctx, k, v, d)
}

func (c *regCache) Del(ctx context.Context, ks ...string) error {
	for _, k := range ks {
		delete(c.h, k)
	}
	return c.fakeCache.Del(ctx, ks...)
}

func (c *regCache) MGet(ctx context.Context, ks ...string) ([][]byte, error) {
	if c.mgetErr != nil {
		return nil, c.mgetErr
	}
	out := make([][]byte, len(ks))
	for i, k := range ks {
		if v, err := c.Get(ctx, k); err == nil {
			out[i] = v
		}
	}
	if f := c.afterMGet; f != nil {
		c.afterMGet = nil
		f()
	}
	return out, nil
}

func (c *regCache) SetXX(ctx context.Context, k string, v []byte, d time.Duration) (bool, error) {
	if c.setXXErr != nil {
		return false, c.setXXErr
	}
	if _, err := c.Get(ctx, k); err != nil {
		return false, nil
	}
	return true, c.Set(ctx, k, v, d)
}

func (c *regCache) HSet(_ context.Context, k, f string, v []byte, _ time.Duration) error {
	if c.beforeHS != nil {
		c.beforeHS()
	}
	if c.h[k] == nil {
		c.h[k] = map[string][]byte{}
	}
	c.h[k][f] = v
	return nil
}

func (c *regCache) HGetAll(_ context.Context, k string) (map[string][]byte, error) {
	out := map[string][]byte{}
	for f, v := range c.h[k] {
		out[f] = v
	}
	return out, nil
}

func (c *regCache) HDel(_ context.Context, k string, fs ...string) error {
	for _, f := range fs {
		delete(c.h[k], f)
	}
	return nil
}

type clock struct{ t time.Time }

func (c *clock) now() time.Time { return c.t }

const (
	uaChromeWin  = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
	uaSafariIOS  = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
	uaFirefoxLin = "Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0"
)

func regSetup(t *testing.T) (*Service, *regCache, *clock) {
	t.Helper()
	clk := &clock{t: time.Date(2026, 11, 29, 9, 0, 0, 0, time.UTC)}
	cache := &regCache{fakeCache: fakeCache{m: map[string][]byte{}, now: clk.now}, h: map[string]map[string][]byte{}}
	st := &fakeStore{recs: map[string]Record{
		"a1": {Role: RoleUser, Status: StatusActive, Version: 1},
		"b2": {Role: RoleUser, Status: StatusActive, Version: 1},
	}}
	svc, err := New(Config{
		Secret: []byte(strings.Repeat("k", 32)), IdleTimeout: 30 * time.Minute,
		RememberIdleTimeout: 7 * 24 * time.Hour,
	}, st, cache)
	if err != nil {
		t.Fatal(err)
	}
	svc.now = clk.now
	return svc, cache, clk
}

func begin(t *testing.T, svc *Service, acc string, remember bool, ua, ip string) string {
	t.Helper()
	tok, exp := svc.Issue(acc, 1, remember)
	if err := svc.Begin(context.Background(), httptest.NewRecorder(), tok, exp, remember, Device{UserAgent: ua, IP: ip}); err != nil {
		t.Fatal(err)
	}
	return tok
}

func TestIdleTimeoutNeedsARegistry(t *testing.T) {
	_, err := New(Config{Secret: []byte(strings.Repeat("k", 32)), IdleTimeout: time.Minute},
		&fakeStore{}, &fakeCache{m: map[string][]byte{}})
	if err == nil {
		t.Fatal("a plain StateStore must be refused when the idle timeout is on")
	}
}

func TestUnregisteredTokenIsRefused(t *testing.T) {
	svc, _, _ := regSetup(t)
	tok, _ := svc.Issue("a1", 1, false)
	if _, err := svc.Authenticate(context.Background(), tok); !errors.Is(err, ErrRevoked) {
		t.Fatalf("got %v, want 401", err)
	}
}

// V7.3.1: a normal session ends after 30 minutes without use.
func TestIdleSessionEnds(t *testing.T) {
	svc, _, clk := regSetup(t)
	ctx := context.Background()
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	clk.t = clk.t.Add(29 * time.Minute)
	if _, err := svc.Authenticate(ctx, tok); err != nil {
		t.Fatalf("used within the timeout: %v", err)
	}
	clk.t = clk.t.Add(30 * time.Minute) // 30 min after the last use
	_, err := svc.Authenticate(ctx, tok)
	if !errors.Is(err, ErrIdle) || !errors.Is(err, ErrRevoked) {
		t.Fatalf("idle session: %v", err)
	}
}

// Use keeps a session alive past the idle timeout, never past its absolute
// lifetime.
func TestUseExtendsIdleNotLifetime(t *testing.T) {
	svc, _, clk := regSetup(t)
	ctx := context.Background()
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	for range 23 { // every 25 min for 9 h 35 min
		clk.t = clk.t.Add(25 * time.Minute)
		if _, err := svc.Authenticate(ctx, tok); err != nil {
			t.Fatalf("at %s: %v", clk.t, err)
		}
	}
	clk.t = clk.t.Add(3 * time.Hour) // past the 12 h lifetime
	if _, err := svc.Authenticate(ctx, tok); !errors.Is(err, ErrExpired) {
		t.Fatalf("past lifetime: %v", err)
	}
}

// "Keep me logged in" gets the longer idle timeout.
func TestRememberedSessionHasLongerIdle(t *testing.T) {
	svc, _, clk := regSetup(t)
	ctx := context.Background()
	tok := begin(t, svc, "a1", true, uaChromeWin, "203.0.113.7")
	clk.t = clk.t.Add(6 * 24 * time.Hour)
	if _, err := svc.Authenticate(ctx, tok); err != nil {
		t.Fatalf("after 6 idle days: %v", err)
	}
	clk.t = clk.t.Add(7*24*time.Hour + time.Second)
	if _, err := svc.Authenticate(ctx, tok); !errors.Is(err, ErrIdle) {
		t.Fatalf("after 7 idle days: %v", err)
	}
}

// Last-seen tracking writes Valkey at most once a minute per session.
func TestTouchWritesAtMostOncePerMinute(t *testing.T) {
	svc, cache, clk := regSetup(t)
	ctx := context.Background()
	tok := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	cache.liveWrites = 0
	for range 120 { // a request every second for two minutes
		clk.t = clk.t.Add(time.Second)
		if _, err := svc.Authenticate(ctx, tok); err != nil {
			t.Fatal(err)
		}
	}
	if cache.liveWrites != 2 {
		t.Fatalf("live key writes in 2 min: %d, want 2", cache.liveWrites)
	}
}

func TestListShowsDevices(t *testing.T) {
	svc, _, clk := regSetup(t)
	ctx := context.Background()
	begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	clk.t = clk.t.Add(2 * time.Minute)
	phone := begin(t, svc, "a1", true, uaSafariIOS, "2001:db8:1234:5678::1")
	begin(t, svc, "b2", false, uaFirefoxLin, "198.51.100.1") // another account
	list, err := svc.List(ctx, "a1")
	if err != nil || len(list) != 2 {
		t.Fatalf("list: %+v, %v", list, err)
	}
	p, _ := svc.Authenticate(ctx, phone)
	got := list[0] // the phone was used last
	if got.ID != p.SessionID || got.Browser != BrowserSafari || got.OS != OSIOS ||
		got.Network != "2001:db8:1234::/48" || !got.Remember || !got.SignedInAt.Equal(clk.t) {
		t.Fatalf("phone: %+v", got)
	}
	if list[1].Browser != BrowserChrome || list[1].OS != OSWindows || list[1].Network != "203.0.113.0/24" {
		t.Fatalf("desktop: %+v", list[1])
	}
}

// V7.5.2: ending one session signs out that device at once and only that
// one; another account's session id is not found.
func TestEndOneSession(t *testing.T) {
	svc, _, _ := regSetup(t)
	ctx := context.Background()
	desk := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	phone := begin(t, svc, "a1", false, uaSafariIOS, "203.0.113.8")
	other := begin(t, svc, "b2", false, uaFirefoxLin, "198.51.100.1")
	pp, _ := svc.Authenticate(ctx, phone)
	po, _ := svc.Authenticate(ctx, other)
	if err := svc.End(ctx, "a1", po.SessionID); !errors.Is(err, ErrNoSession) {
		t.Fatalf("ending another account's session: %v", err)
	}
	if _, err := svc.Authenticate(ctx, other); err != nil {
		t.Fatalf("other account must stay signed in: %v", err)
	}
	if err := svc.End(ctx, "a1", pp.SessionID); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Authenticate(ctx, phone); !errors.Is(err, ErrRevoked) {
		t.Fatalf("ended phone: %v", err)
	}
	if _, err := svc.Authenticate(ctx, desk); err != nil {
		t.Fatalf("desktop must stay: %v", err)
	}
	if err := svc.End(ctx, "a1", pp.SessionID); !errors.Is(err, ErrNoSession) {
		t.Fatalf("ending twice: %v", err)
	}
	if list, _ := svc.List(ctx, "a1"); len(list) != 1 {
		t.Fatalf("list after end: %+v", list)
	}
}

func TestEndOthersKeepsThisDevice(t *testing.T) {
	svc, _, _ := regSetup(t)
	ctx := context.Background()
	this := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	a := begin(t, svc, "a1", false, uaSafariIOS, "203.0.113.8")
	b := begin(t, svc, "a1", true, uaFirefoxLin, "203.0.113.9")
	p, _ := svc.Authenticate(ctx, this)
	n, err := svc.EndOthers(ctx, "a1", p.SessionID)
	if err != nil || n != 2 {
		t.Fatalf("ended %d, %v", n, err)
	}
	for _, tok := range []string{a, b} {
		if _, err := svc.Authenticate(ctx, tok); !errors.Is(err, ErrRevoked) {
			t.Fatalf("other device: %v", err)
		}
	}
	if _, err := svc.Authenticate(ctx, this); err != nil {
		t.Fatalf("this device: %v", err)
	}
	if n, _ := svc.EndOthers(ctx, "a1", p.SessionID); n != 0 {
		t.Fatalf("second call ended %d", n)
	}
}

func TestRevokeAndBumpEmptyTheList(t *testing.T) {
	svc, _, _ := regSetup(t)
	ctx := context.Background()
	a := begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	begin(t, svc, "a1", false, uaSafariIOS, "203.0.113.8")
	if err := svc.Revoke(ctx, a); err != nil {
		t.Fatal(err)
	}
	if list, _ := svc.List(ctx, "a1"); len(list) != 1 {
		t.Fatalf("after log out: %+v", list)
	}
	if _, err := svc.BumpVersion(ctx, "a1"); err != nil {
		t.Fatal(err)
	}
	if list, _ := svc.List(ctx, "a1"); len(list) != 0 {
		t.Fatalf("after bump: %+v", list)
	}
}

// An idle session drops off the list.
func TestListPrunesIdleSessions(t *testing.T) {
	svc, cache, clk := regSetup(t)
	ctx := context.Background()
	begin(t, svc, "a1", false, uaChromeWin, "203.0.113.7")
	clk.t = clk.t.Add(31 * time.Minute)
	list, err := svc.List(ctx, "a1")
	if err != nil || len(list) != 0 {
		t.Fatalf("list: %+v, %v", list, err)
	}
	if len(cache.h[registryKey("a1")]) != 0 {
		t.Fatalf("stale entry kept: %v", cache.h)
	}
}

func TestParseUserAgent(t *testing.T) {
	for _, tc := range []struct{ ua, browser, os string }{
		{uaChromeWin, BrowserChrome, OSWindows},
		{uaSafariIOS, BrowserSafari, OSIOS},
		{uaFirefoxLin, BrowserFirefox, OSLinux},
		{"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0", BrowserEdge, OSWindows},
		{"Mozilla/5.0 (Linux; Android 14; SM-S918B) AppleWebKit/537.36 (KHTML, like Gecko) SamsungBrowser/26.0 Chrome/122.0.0.0 Mobile Safari/537.36", BrowserSamsung, OSAndroid},
		{"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15", BrowserSafari, OSMacOS},
		{"Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", BrowserChrome, OSChromeOS},
		{"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 OPR/115.0.0.0", BrowserOpera, OSMacOS},
		{"curl/8.5.0", BrowserOther, OSOther},
		{"", BrowserOther, OSOther},
	} {
		if b, o := browserOf(tc.ua), osOf(tc.ua); b != tc.browser || o != tc.os {
			t.Errorf("%q: got %s/%s, want %s/%s", tc.ua, b, o, tc.browser, tc.os)
		}
	}
}

func TestNetworkKeepsOnlyThePrefix(t *testing.T) {
	for in, want := range map[string]string{
		"203.0.113.77":        "203.0.113.0/24",
		"::ffff:203.0.113.77": "203.0.113.0/24",
		"2001:db8:abcd:12::9": "2001:db8:abcd::/48",
		"":                    "",
		"not-an-ip":           "",
	} {
		if got := networkOf(in); got != want {
			t.Errorf("%q: got %q, want %q", in, got, want)
		}
	}
}
