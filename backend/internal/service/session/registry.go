package session

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"time"
)

// The session registry (architecture decisions v2.16) lives in Valkey:
//
//   - session:live:<sid> holds the unix time the session was last marked
//     used. Its TTL is the idle timeout (never past the token's expiry), so
//     a session that is not used for that long disappears on its own. A
//     token whose live key is missing gets 401.
//   - session:reg:<account> is a hash of sid → device entry (browser, OS,
//     network, sign-in time), listed on the sessions page. An entry whose
//     live key is gone is stale and pruned on the next read. Register writes
//     the live key before the entry, so a fresh entry always has its key.
//
// The sid is the token's random jti. It names a session; it is not a
// credential, because a token also needs the HMAC signature.

// ErrIdle means the session was not used within the idle timeout, or it
// was signed out from another device. It wraps ErrRevoked, so every 401
// check that knows ErrRevoked covers it.
var ErrIdle = fmt.Errorf("%w (idle or ended elsewhere)", ErrRevoked)

// ErrNoSession is returned by End when the account has no live session with
// that id. Another account's session is never found.
var ErrNoSession = errors.New("session: no such session")

// Device is what the sign-in request tells about the browser.
type Device struct {
	UserAgent string
	IP        string // client address resolved by RealIP
}

// Info is one live session of an account, for the sessions page.
type Info struct {
	ID         string
	Browser    string // one of the Browser* values
	OS         string // one of the OS* values
	Network    string // the client network (IPv4 /24, IPv6 /48), "" when unknown
	SignedInAt time.Time
	LastActive time.Time
	ExpiresAt  time.Time
	Remember   bool
}

type entry struct {
	Created  int64  `json:"c"`
	Expires  int64  `json:"e"`
	Remember bool   `json:"r,omitempty"`
	Browser  string `json:"b"`
	OS       string `json:"o"`
	Network  string `json:"n,omitempty"`
}

func liveKey(sid string) string     { return "session:live:" + sid }
func registryKey(acc string) string { return "session:reg:" + acc }

// idleFor is the idle timeout of a token kind.
func (s *Service) idleFor(remember bool) time.Duration {
	if remember {
		return s.cfg.RememberIdleTimeout
	}
	return s.cfg.IdleTimeout
}

// liveTTL is how long the live key may stay: the idle timeout, cut at the
// token's expiry.
func (s *Service) liveTTL(c claims, now time.Time) time.Duration {
	ttl := s.idleFor(c.Rem)
	if left := time.Unix(c.Exp, 0).Sub(now); left < ttl {
		ttl = left
	}
	return ttl
}

// Registered reports whether sessions are tracked (idle timeout on).
func (s *Service) Registered() bool { return s.reg != nil }

// IdleTimeouts returns the idle timeout of a normal and of a "keep me
// logged in" session.
func (s *Service) IdleTimeouts() (normal, remember time.Duration) {
	return s.cfg.IdleTimeout, s.cfg.RememberIdleTimeout
}

// Register records a freshly issued token: its live key and its registry
// entry. Without a registry it does nothing. A token that is not registered
// is refused by Authenticate when the registry is on.
func (s *Service) Register(ctx context.Context, token string, d Device) error {
	if s.reg == nil {
		return nil
	}
	c, err := s.parse(token)
	if err != nil {
		return err
	}
	if c.Jti == "" {
		return ErrInvalidToken
	}
	now := s.now()
	b, err := json.Marshal(entry{
		Created: now.Unix(), Expires: c.Exp, Remember: c.Rem,
		Browser: browserOf(d.UserAgent), OS: osOf(d.UserAgent), Network: networkOf(d.IP),
	})
	if err != nil {
		return err
	}
	// Live key first, then the entry. List prunes an entry whose live key is
	// missing, so with the entry first, a List from another request (a second
	// sign-in, an open sessions page) between the two writes would delete the
	// entry of a valid session and hide it from "sign out others". A live key
	// without an entry is harmless: nobody lists it, no cookie is set when
	// the entry write fails, and the key ends with its idle timeout.
	if err := s.reg.Set(ctx, liveKey(c.Jti), []byte(strconv.FormatInt(now.Unix(), 10)), s.liveTTL(c, now)); err != nil {
		return fmt.Errorf("session: register: %w", err)
	}
	if err := s.reg.HSet(ctx, registryKey(c.Sub), c.Jti, b, time.Unix(c.Exp, 0).Sub(now)); err != nil {
		return fmt.Errorf("session: register: %w", err)
	}
	// Stale entries cost only space; a failed prune is retried next time.
	list, err := s.List(ctx, c.Sub)
	if err != nil {
		return nil
	}
	s.capDevices(ctx, c.Sub, c.Jti, list)
	return nil
}

// MaxDevices is how many sessions one account keeps. A new sign-in over the
// limit signs out the ones signed in longest ago, so the registry hash, and
// every list read, stays small.
const MaxDevices = 20

// capDevices ends the oldest sessions of the account beyond MaxDevices,
// never the one just registered. Best effort: a failure leaves the extra
// sessions until the next sign-in.
func (s *Service) capDevices(ctx context.Context, accountID, keep string, list []Info) {
	extra := len(list) - MaxDevices
	if extra <= 0 {
		return
	}
	old := slices.Clone(list)
	// Signed in longest ago first. Sign-in time has a resolution of one
	// second, so a tie goes to the session used least recently, then by id,
	// to make the choice the same on every call.
	slices.SortFunc(old, func(a, b Info) int {
		return cmp.Or(a.SignedInAt.Compare(b.SignedInAt), a.LastActive.Compare(b.LastActive), strings.Compare(a.ID, b.ID))
	})
	var ids []string
	for _, i := range old {
		if len(ids) == extra {
			break
		}
		if i.ID != keep {
			ids = append(ids, i.ID)
		}
	}
	if err := s.drop(ctx, accountID, ids); err != nil {
		slog.WarnContext(ctx, "session: could not end the oldest sessions over the limit", "error", err)
	}
}

// checkLive reads the revoked mark and the live key in one round trip. It
// returns when the session was last marked used.
func (s *Service) checkLive(ctx context.Context, token string, c claims) (int64, error) {
	if c.Jti == "" {
		return 0, ErrIdle
	}
	vals, err := s.reg.MGet(ctx, revokedKey(token), liveKey(c.Jti))
	if err != nil {
		return 0, fmt.Errorf("session: check live: %w", err)
	}
	if vals[0] != nil {
		return 0, ErrRevoked
	}
	if vals[1] == nil {
		return 0, ErrIdle
	}
	last, _ := strconv.ParseInt(string(vals[1]), 10, 64)
	return last, nil
}

// touch moves the idle deadline, at most once per TouchEvery: most requests
// write nothing. SET XX never brings back a live key that End or the idle
// timeout removed meanwhile. A failed write is not an error for the request:
// the session then ends at its old deadline unless a later request refreshes
// it, so it is logged (the error only, no token, key or address).
func (s *Service) touch(ctx context.Context, c claims, last int64) {
	now := s.now()
	if now.Sub(time.Unix(last, 0)) < s.cfg.TouchEvery {
		return
	}
	ttl := s.liveTTL(c, now)
	if ttl <= 0 {
		return
	}
	if _, err := s.reg.SetXX(ctx, liveKey(c.Jti), []byte(strconv.FormatInt(now.Unix(), 10)), ttl); err != nil && ctx.Err() == nil {
		// Not when the client went away: a canceled request is not a fault.
		slog.WarnContext(ctx, "session: could not move the idle deadline", "error", err)
	}
}

// List returns the live sessions of the account, most recently used first,
// and prunes stale entries.
func (s *Service) List(ctx context.Context, accountID string) ([]Info, error) {
	if s.reg == nil {
		return nil, nil
	}
	m, err := s.reg.HGetAll(ctx, registryKey(accountID))
	if err != nil {
		return nil, fmt.Errorf("session: list: %w", err)
	}
	ids := make([]string, 0, len(m))
	for id := range m {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	keys := make([]string, len(ids))
	for i, id := range ids {
		keys[i] = liveKey(id)
	}
	live, err := s.reg.MGet(ctx, keys...)
	if err != nil {
		return nil, fmt.Errorf("session: list: %w", err)
	}
	var out []Info
	var stale []string
	for i, id := range ids {
		var e entry
		if live[i] == nil || json.Unmarshal(m[id], &e) != nil {
			stale = append(stale, id)
			continue
		}
		last, _ := strconv.ParseInt(string(live[i]), 10, 64)
		out = append(out, Info{
			ID: id, Browser: e.Browser, OS: e.OS, Network: e.Network,
			SignedInAt: time.Unix(e.Created, 0).UTC(), LastActive: time.Unix(last, 0).UTC(),
			ExpiresAt: time.Unix(e.Expires, 0).UTC(), Remember: e.Remember,
		})
	}
	if len(stale) > 0 {
		_ = s.reg.HDel(ctx, registryKey(accountID), stale...)
	}
	slices.SortStableFunc(out, func(a, b Info) int { return b.LastActive.Compare(a.LastActive) })
	return out, nil
}

// End signs out one session of the account. A session id the account does
// not own, or one that already ended, is ErrNoSession.
func (s *Service) End(ctx context.Context, accountID, sid string) error {
	if s.reg == nil {
		return ErrNoSession
	}
	list, err := s.List(ctx, accountID)
	if err != nil {
		return err
	}
	if !slices.ContainsFunc(list, func(i Info) bool { return i.ID == sid }) {
		return ErrNoSession
	}
	return s.drop(ctx, accountID, []string{sid})
}

// EndOthers signs out every session of the account except keep and returns
// how many it ended.
func (s *Service) EndOthers(ctx context.Context, accountID, keep string) (int, error) {
	list, err := s.List(ctx, accountID)
	if err != nil {
		return 0, err
	}
	var ids []string
	for _, i := range list {
		if i.ID != keep {
			ids = append(ids, i.ID)
		}
	}
	if len(ids) == 0 {
		return 0, nil
	}
	return len(ids), s.drop(ctx, accountID, ids)
}

// drop removes the live keys (the sessions end at once) and then the
// entries.
func (s *Service) drop(ctx context.Context, accountID string, ids []string) error {
	keys := make([]string, len(ids))
	for i, id := range ids {
		keys[i] = liveKey(id)
	}
	if err := s.reg.Del(ctx, keys...); err != nil {
		return fmt.Errorf("session: end: %w", err)
	}
	if err := s.reg.HDel(ctx, registryKey(accountID), ids...); err != nil {
		return fmt.Errorf("session: end: %w", err)
	}
	return nil
}

// dropAll ends every registered session of the account, after a version
// bump.
func (s *Service) dropAll(ctx context.Context, accountID string) error {
	m, err := s.reg.HGetAll(ctx, registryKey(accountID))
	if err != nil {
		return fmt.Errorf("session: end all: %w", err)
	}
	keys := []string{registryKey(accountID)}
	for id := range m {
		keys = append(keys, liveKey(id))
	}
	if err := s.reg.Del(ctx, keys...); err != nil {
		return fmt.Errorf("session: end all: %w", err)
	}
	return nil
}

// Browser and OS values of a session, parsed from the User-Agent at sign-in.
// Only these names are stored, never the raw header.
const (
	BrowserEdge    = "edge"
	BrowserOpera   = "opera"
	BrowserSamsung = "samsung"
	BrowserFirefox = "firefox"
	BrowserChrome  = "chrome"
	BrowserSafari  = "safari"
	BrowserOther   = "other"

	OSWindows  = "windows"
	OSIOS      = "ios"
	OSAndroid  = "android"
	OSChromeOS = "chromeos"
	OSMacOS    = "macos"
	OSLinux    = "linux"
	OSOther    = "other"
)

// browserOf names the browser. Order matters: Edge, Opera and Samsung also
// say Chrome and Safari; Chrome also says Safari.
func browserOf(ua string) string {
	for _, b := range []struct{ name, marks string }{
		{BrowserEdge, "Edg/|EdgA/|EdgiOS/"},
		{BrowserOpera, "OPR/|OPiOS/"},
		{BrowserSamsung, "SamsungBrowser/"},
		{BrowserFirefox, "Firefox/|FxiOS/"},
		{BrowserChrome, "Chrome/|CriOS/|Chromium/"},
	} {
		for m := range strings.SplitSeq(b.marks, "|") {
			if strings.Contains(ua, m) {
				return b.name
			}
		}
	}
	if strings.Contains(ua, "Safari/") && strings.Contains(ua, "Version/") {
		return BrowserSafari
	}
	return BrowserOther
}

// osOf names the operating system. iOS says "like Mac OS X" and Android
// says Linux, so they come first.
func osOf(ua string) string {
	switch {
	case strings.Contains(ua, "Windows NT"):
		return OSWindows
	case strings.Contains(ua, "iPhone"), strings.Contains(ua, "iPad"), strings.Contains(ua, "iPod"):
		return OSIOS
	case strings.Contains(ua, "Android"):
		return OSAndroid
	case strings.Contains(ua, "CrOS"):
		return OSChromeOS
	case strings.Contains(ua, "Macintosh"), strings.Contains(ua, "Mac OS X"):
		return OSMacOS
	case strings.Contains(ua, "Linux"):
		return OSLinux
	}
	return OSOther
}

// networkOf keeps only the network of the client address (IPv4 /24, IPv6
// /48): enough to tell "home" from "somewhere else", not the exact address.
func networkOf(ip string) string {
	a, err := netip.ParseAddr(ip)
	if err != nil {
		return ""
	}
	a = a.Unmap()
	bits := 48
	if a.Is4() {
		bits = 24
	}
	p, err := a.Prefix(bits)
	if err != nil {
		return ""
	}
	return p.String()
}
