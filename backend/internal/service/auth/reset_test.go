package auth

import (
	"bytes"
	"context"
	"errors"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/mailer"
	applog "github.com/suppakorn-tae/cre-website/backend/internal/platform/log"
)

var resetOTPPattern = regexp.MustCompile(`[0-9]{6}`)

type resetEnv struct {
	s     *ResetService
	store *loginFakeStore
	sess  *loginFakeSessions
	mail  *mailer.Fake
	cache *loginMemCache
}

func resetNewEnv(t *testing.T) resetEnv {
	t.Helper()
	st := &loginFakeStore{accs: map[string]LoginAccount{
		"a@example.com": {ID: "a", PasswordHash: loginMustHash(t, "old-password"), Status: "active", Version: 1},
		"g@example.com": {ID: "g", HasGoogle: true, Status: "active", Version: 1},
		"off@example.com": {
			ID: "off", PasswordHash: loginMustHash(t, "old-password"), Status: "deactivated",
			Version: 1,
		},
	}}
	e := resetEnv{store: st, sess: &loginFakeSessions{}, mail: &mailer.Fake{}, cache: loginNewMemCache()}
	s, err := NewResetService(st, e.sess, e.cache, e.mail, nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Async = func(f func()) { f() }
	e.s = s
	return e
}

// code requests a code for email and returns the OTP from the sent e-mail.
func (e resetEnv) code(t *testing.T, email string) string {
	t.Helper()
	n := len(e.mail.Sent())
	if _, err := e.s.RequestCode(context.Background(), email); err != nil {
		t.Fatal(err)
	}
	sent := e.mail.Sent()
	if len(sent) != n+1 {
		t.Fatalf("no e-mail sent to %s", email)
	}
	return resetOTPPattern.FindString(sent[n].Subject + sent[n].Body)
}

func TestRequestCodeSameAnswerForAnyEmail(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	var chs []ResetChallenge
	for _, em := range []string{"a@example.com", "nobody@example.com", "g@example.com", "off@example.com"} {
		ch, err := e.s.RequestCode(ctx, em)
		if err != nil {
			t.Fatalf("%s: %v", em, err)
		}
		chs = append(chs, ch)
	}
	for _, c := range chs[1:] {
		if c != chs[0] {
			t.Fatalf("challenges differ: %+v vs %+v", c, chs[0])
		}
	}
	sent := e.mail.Sent()
	if len(sent) != 2 || sent[0].To != "a@example.com" || sent[1].To != "g@example.com" {
		t.Fatalf("sent = %+v, want e-mails to a@ and g@ only", sent)
	}
	if resetOTPPattern.MatchString(sent[1].Subject+sent[1].Body) || !strings.Contains(sent[1].Body, "Google") {
		t.Fatalf("google mail wrong: %+v", sent[1])
	}
}

func TestRequestCodeCooldownAppliesToEveryEmail(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	for _, em := range []string{"a@example.com", "nobody@example.com"} {
		if _, err := e.s.RequestCode(ctx, em); err != nil {
			t.Fatal(err)
		}
		if _, err := e.s.RequestCode(ctx, em); !errors.Is(err, ErrResetCooldown) {
			t.Fatalf("%s second request: %v, want cool-down", em, err)
		}
	}
}

func TestResetSetsPasswordAndEndsSessions(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	code := e.code(t, "a@example.com")
	if err := e.s.Reset(ctx, "A@example.com", code, "brand-new-pass", "brand-new-pass"); err != nil {
		t.Fatal(err)
	}
	if len(e.sess.bumped) != 1 || e.sess.bumped[0] != "a" {
		t.Errorf("bumped = %v, want [a]", e.sess.bumped)
	}
	if !VerifyPassword("brand-new-pass", e.store.accs["a@example.com"].PasswordHash) {
		t.Error("new password not stored")
	}
	// The code is spent.
	if err := e.s.Reset(ctx, "a@example.com", code, "another-pass-1", "another-pass-1"); !errors.Is(err, ErrResetOTPInvalid) {
		t.Errorf("reuse: %v, want invalid", err)
	}
}

func TestResetOTPFailures(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()

	if err := e.s.Reset(ctx, "nobody@example.com", "123456", "brand-new-pass", "brand-new-pass"); !errors.Is(err, ErrResetOTPInvalid) {
		t.Errorf("never issued: %v, want invalid", err)
	}

	code := e.code(t, "a@example.com")
	wrong := "000000"
	if code == wrong {
		wrong = "111111"
	}
	for i := 1; i <= 5; i++ {
		if err := e.s.Reset(ctx, "a@example.com", wrong, "brand-new-pass", "brand-new-pass"); !errors.Is(err, ErrResetOTPInvalid) {
			t.Fatalf("attempt %d: %v, want invalid", i, err)
		}
	}
	// More than 5 wrong attempts: even the right code is refused.
	if err := e.s.Reset(ctx, "a@example.com", code, "brand-new-pass", "brand-new-pass"); !errors.Is(err, ErrResetOTPLocked) {
		t.Fatalf("sixth attempt: %v, want locked", err)
	}
	if len(e.sess.bumped) != 0 {
		t.Error("sessions bumped without a successful reset")
	}
	if !VerifyPassword("old-password", e.store.accs["a@example.com"].PasswordHash) {
		t.Error("password changed")
	}
}

func TestResetFifthAttemptStillWorks(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	code := e.code(t, "a@example.com")
	wrong := "000000"
	if code == wrong {
		wrong = "111111"
	}
	for range 4 {
		_ = e.s.Reset(ctx, "a@example.com", wrong, "brand-new-pass", "brand-new-pass")
	}
	if err := e.s.Reset(ctx, "a@example.com", code, "brand-new-pass", "brand-new-pass"); err != nil {
		t.Fatalf("fifth attempt: %v", err)
	}
}

func TestRequestCodeWithoutMailer(t *testing.T) {
	e := resetNewEnv(t)
	s, err := NewResetService(e.store, e.sess, e.cache, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, em := range []string{"a@example.com", "nobody@example.com"} {
		if _, err := s.RequestCode(context.Background(), em); !errors.Is(err, ErrResetMailUnavailable) {
			t.Errorf("%s: %v, want ErrResetMailUnavailable", em, err)
		}
	}
}

func TestResetPasswordValidationKeepsCode(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	code := e.code(t, "a@example.com")
	if err := e.s.Reset(ctx, "a@example.com", code, "short", "short"); !errors.Is(err, ErrResetPasswordShort) {
		t.Errorf("short: %v", err)
	}
	if err := e.s.Reset(ctx, "a@example.com", code, "brand-new-pass", "different-pass"); !errors.Is(err, ErrResetPasswordMismatch) {
		t.Errorf("mismatch: %v", err)
	}
	if err := e.s.Reset(ctx, "a@example.com", code, "brand-new-pass", "brand-new-pass"); err != nil {
		t.Errorf("valid after bad password: %v", err)
	}
}

func TestResetConcurrentSameCodeSucceedsOnce(t *testing.T) {
	e := resetNewEnv(t)
	code := e.code(t, "a@example.com")
	const n = 4 // below the 5-attempt lock
	var wg sync.WaitGroup
	errs := make([]error, n)
	for i := range n {
		wg.Add(1)
		go func() {
			defer wg.Done()
			errs[i] = e.s.Reset(context.Background(), "a@example.com", code, "brand-new-pass", "brand-new-pass")
		}()
	}
	wg.Wait()
	ok := 0
	for _, err := range errs {
		switch {
		case err == nil:
			ok++
		case !errors.Is(err, ErrResetOTPInvalid):
			t.Errorf("unexpected error: %v", err)
		}
	}
	if ok != 1 || len(e.sess.bumped) != 1 {
		t.Errorf("successes = %d, bumps = %d, want 1 and 1", ok, len(e.sess.bumped))
	}
}

func TestRequestCodeSendFailureIsLoggedCountedAndKeepsCooldown(t *testing.T) {
	var buf bytes.Buffer
	st := &loginFakeStore{accs: map[string]LoginAccount{
		"a@example.com": {ID: "a", PasswordHash: loginMustHash(t, "old-password"), Status: "active", Version: 1},
	}}
	m := &mailer.Fake{Err: errors.New("smtp down")}
	s, err := NewResetService(st, &loginFakeSessions{}, loginNewMemCache(), m, applog.New(&buf, "info"))
	if err != nil {
		t.Fatal(err)
	}
	s.Async = func(f func()) { f() }
	ctx := applog.WithRequestID(context.Background(), "req-123")
	before := resetFailureCount(t, "reset_code")

	// The answer stays the same as for an unknown e-mail.
	if _, err := s.RequestCode(ctx, "A@Example.com "); err != nil {
		t.Fatalf("answer must not reveal the failure: %v", err)
	}
	if !strings.Contains(buf.String(), `"request_id":"req-123"`) || !strings.Contains(buf.String(), "smtp down") {
		t.Fatalf("log lacks request id or cause: %s", buf.String())
	}
	if got := resetFailureCount(t, "reset_code"); got != before+1 {
		t.Fatalf("failure counter = %v, want %v", got, before+1)
	}
	// An immediate retry answers the same for the failed-send e-mail and an
	// unknown one (no enumeration oracle): both hit the cool-down.
	_, errKnown := s.RequestCode(ctx, "a@example.com")
	if _, err := s.RequestCode(ctx, "nobody@example.com"); err != nil {
		t.Fatal(err)
	}
	_, errUnknown := s.RequestCode(ctx, "nobody@example.com")
	if !errors.Is(errKnown, ErrResetCooldown) || !errors.Is(errUnknown, ErrResetCooldown) {
		t.Fatalf("retry answers differ: known=%v unknown=%v", errKnown, errUnknown)
	}
}

func TestRequestCodeMailerOnlyForEligibleAccount(t *testing.T) {
	e := resetNewEnv(t)
	for _, em := range []string{"nobody@example.com", "off@example.com"} {
		if _, err := e.s.RequestCode(context.Background(), em); err != nil {
			t.Fatal(err)
		}
	}
	if n := len(e.mail.Sent()); n != 0 {
		t.Fatalf("sent %d e-mails for unknown or deactivated accounts, want 0", n)
	}
}

// resetFailureCount reads one label of MailFailures through a throw-away
// registry, so the test needs no extra module.
func resetFailureCount(t *testing.T, kind string) float64 {
	t.Helper()
	reg := prometheus.NewRegistry()
	reg.MustRegister(MailFailures)
	mfs, err := reg.Gather()
	if err != nil {
		t.Fatal(err)
	}
	for _, mf := range mfs {
		for _, m := range mf.GetMetric() {
			for _, l := range m.GetLabel() {
				if l.GetName() == "kind" && l.GetValue() == kind {
					return m.GetCounter().GetValue()
				}
			}
		}
	}
	return 0
}

// The answer time does not tell a registered e-mail from an unknown or a
// Google-only one (BR-22): the slow Argon2id hash of the code runs off the
// request path, with the e-mail send.
func TestRequestCodeTimingSimilar(t *testing.T) {
	e := resetNewEnv(t)
	var later []func()
	e.s.Async = func(f func()) { later = append(later, f) }
	ctx := context.Background()
	avg := func(email string) time.Duration {
		var total time.Duration
		for range 5 {
			_ = e.cache.Del(ctx, resetCooldownKey(email))
			start := time.Now()
			if _, err := e.s.RequestCode(ctx, email); err != nil {
				t.Fatalf("%s: %v", email, err)
			}
			total += time.Since(start)
		}
		return total / 5
	}
	known, unknown, google := avg("a@example.com"), avg("nobody@example.com"), avg("g@example.com")
	lo, hi := min(known, unknown, google), max(known, unknown, google)
	if hi > 3*lo+time.Millisecond {
		t.Errorf("timing differs: registered %v, unknown %v, google-only %v", known, unknown, google)
	}
	// Control: the deferred work stores the code and sends it.
	for _, f := range later {
		f()
	}
	if _, err := e.cache.Get(ctx, resetCodeKey("a@example.com")); err != nil {
		t.Fatalf("code not stored after the async work: %v", err)
	}
}

// A wrong code gets the same answer, and the same lock after five tries,
// whether or not the e-mail has a code (so whether or not it has an account).
func TestResetWrongCodeSameAnswerWithOrWithoutCode(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	wrong := "000000"
	try := func(email string) error {
		return e.s.Reset(ctx, email, wrong, "brand-new-pass", "brand-new-pass")
	}
	for _, email := range []string{"a@example.com", "nobody@example.com", "g@example.com"} {
		if email == "a@example.com" {
			if c := e.code(t, email); c == wrong {
				wrong = "111111"
			}
		}
		for i := 1; i <= 5; i++ {
			if err := try(email); !errors.Is(err, ErrResetOTPInvalid) {
				t.Fatalf("%s attempt %d: %v, want invalid", email, i, err)
			}
		}
		// The lock holds for the whole window, also after the real code is
		// dropped: tries 6, 7 and 8 all answer locked.
		for i := 6; i <= 8; i++ {
			if err := try(email); !errors.Is(err, ErrResetOTPLocked) {
				t.Fatalf("%s attempt %d: %v, want locked", email, i, err)
			}
		}
		// Asking for a new code starts a new count, for every e-mail.
		_ = e.cache.Del(ctx, resetCooldownKey(email))
		if _, err := e.s.RequestCode(ctx, email); err != nil {
			t.Fatalf("%s request: %v", email, err)
		}
		if err := try(email); !errors.Is(err, ErrResetOTPInvalid) {
			t.Fatalf("%s after a new code: %v, want invalid", email, err)
		}
	}
}

// A locked answer runs the same Argon2id hash as an invalid one, for a real
// and an unknown e-mail.
func TestResetLockedTimingSimilar(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	e.code(t, "a@example.com")
	lock := func(email string) time.Duration {
		for range 5 {
			_ = e.s.Reset(ctx, email, "000000", "brand-new-pass", "brand-new-pass")
		}
		var total time.Duration
		for range 3 {
			start := time.Now()
			if err := e.s.Reset(ctx, email, "000000", "brand-new-pass", "brand-new-pass"); !errors.Is(err, ErrResetOTPLocked) {
				t.Fatalf("%s: %v, want locked", email, err)
			}
			total += time.Since(start)
		}
		return total / 3
	}
	known, unknown := lock("a@example.com"), lock("nobody@example.com")
	lo, hi := min(known, unknown), max(known, unknown)
	if hi > 3*lo+time.Millisecond {
		t.Errorf("locked timing differs: known %v, unknown %v", known, unknown)
	}
	if lo < time.Millisecond {
		t.Errorf("a locked answer took %v: the Argon2id hash did not run", lo)
	}
}

// A wrong code takes about as long for an e-mail with no code as for one
// with a code: both run one Argon2id hash.
func TestResetWrongCodeTimingSimilar(t *testing.T) {
	e := resetNewEnv(t)
	ctx := context.Background()
	e.code(t, "a@example.com")
	avg := func(email string) time.Duration {
		var total time.Duration
		for i := range 4 {
			_ = e.cache.Del(ctx, resetAttemptsKey(email))
			start := time.Now()
			err := e.s.Reset(ctx, email, "00000"+string(rune('0'+i)), "brand-new-pass", "brand-new-pass")
			if !errors.Is(err, ErrResetOTPInvalid) {
				t.Fatalf("%s: %v, want invalid", email, err)
			}
			total += time.Since(start)
		}
		return total / 4
	}
	with, without := avg("a@example.com"), avg("nobody@example.com")
	lo, hi := min(with, without), max(with, without)
	if hi > 3*lo+time.Millisecond {
		t.Errorf("timing differs: with a code %v, without %v", with, without)
	}
	if lo < time.Millisecond {
		t.Errorf("a wrong code took %v: the Argon2id hash did not run", lo)
	}
}
