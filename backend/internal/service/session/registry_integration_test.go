package session_test

import (
	"context"
	"fmt"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/testcontainers/testcontainers-go"
	"github.com/testcontainers/testcontainers-go/wait"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/valkey"
	"github.com/suppakorn-tae/cre-website/backend/internal/service/session"
)

// activeStore answers every account as active at version 1.
type activeStore struct{}

func (activeStore) GetRecord(context.Context, string) (session.Record, error) {
	return session.Record{Role: session.RoleUser, Status: session.StatusActive, Version: 1}, nil
}
func (activeStore) BumpVersion(context.Context, string) (int, error) { return 2, nil }
func (activeStore) GetProfile(context.Context, string) (session.Profile, error) {
	return session.Profile{}, nil
}

// hooked is a real Valkey client that calls after() once a live key or a
// registry entry has been written, standing for a second request that runs
// at that moment.
type hooked struct {
	*valkey.Client
	after func(op string)
}

func (h *hooked) Set(ctx context.Context, k string, v []byte, d time.Duration) error {
	err := h.Client.Set(ctx, k, v, d)
	if err == nil && strings.HasPrefix(k, "session:live:") && h.after != nil {
		h.after("live key")
	}
	return err
}

func (h *hooked) HSet(ctx context.Context, k, f string, v []byte, d time.Duration) error {
	err := h.Client.HSet(ctx, k, f, v, d)
	if err == nil && h.after != nil {
		h.after("entry")
	}
	return err
}

func startRegistryValkey(t *testing.T) *valkey.Client {
	t.Helper()
	if testing.Short() {
		t.Skip("integration test needs Docker")
	}
	ctx := context.Background()
	ctr, err := testcontainers.GenericContainer(ctx, testcontainers.GenericContainerRequest{
		ContainerRequest: testcontainers.ContainerRequest{
			Image:        "valkey/valkey:8-alpine",
			ExposedPorts: []string{"6379/tcp"},
			WaitingFor:   wait.ForLog("Ready to accept connections").WithStartupTimeout(time.Minute),
		},
		Started: true,
	})
	if err != nil {
		t.Fatalf("start valkey: %v", err)
	}
	t.Cleanup(func() { _ = testcontainers.TerminateContainer(ctr) })
	ep, err := ctr.PortEndpoint(ctx, "6379/tcp", "redis")
	if err != nil {
		t.Fatal(err)
	}
	c, err := valkey.New(ep)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = c.Close() })
	return c
}

func newRegistrySvc(t *testing.T, cache *hooked) *session.Service {
	t.Helper()
	svc, err := session.New(session.Config{
		Secret: []byte(strings.Repeat("k", 32)), IdleTimeout: 30 * time.Minute,
		RememberIdleTimeout: 7 * 24 * time.Hour,
	}, activeStore{}, cache)
	if err != nil {
		t.Fatal(err)
	}
	return svc
}

func signIn(t *testing.T, svc *session.Service, acc string) string {
	t.Helper()
	tok, exp := svc.Issue(acc, 1, false)
	err := svc.Begin(context.Background(), httptest.NewRecorder(), tok, exp, false,
		session.Device{UserAgent: "Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0", IP: "203.0.113.7"})
	if err != nil {
		t.Error(err) // not Fatal: also called from goroutines
	}
	return tok
}

// A second request of the same account lists at each step of a sign-in
// (after the live key, after the entry). The new session must still be
// listed, and "sign out others" must reach it. With the entry written
// before the live key, that list pruned the entry of a valid session.
func TestRegisterSurvivesAListBetweenItsWrites(t *testing.T) {
	cache := &hooked{Client: startRegistryValkey(t)}
	svc := newRegistrySvc(t, cache)
	ctx := context.Background()
	const acc = "acc-race"

	this := signIn(t, svc, acc)
	me, err := svc.Authenticate(ctx, this)
	if err != nil {
		t.Fatal(err)
	}

	cache.after = func(string) { _, _ = svc.List(ctx, acc) }
	second := signIn(t, svc, acc)
	cache.after = nil

	p2, err := svc.Authenticate(ctx, second)
	if err != nil {
		t.Fatalf("the new session does not work: %v", err)
	}
	list, err := svc.List(ctx, acc)
	if err != nil || len(list) != 2 {
		t.Fatalf("list: %+v, %v", list, err)
	}
	n, err := svc.EndOthers(ctx, acc, me.SessionID)
	if err != nil || n != 1 {
		t.Fatalf("sign out others ended %d: %v", n, err)
	}
	if _, err := svc.Authenticate(ctx, second); err == nil {
		t.Fatalf("session %s survived sign out others", p2.SessionID)
	}
}

// Many sign-ins and many lists of one account at once: every session that
// signed in is listed afterwards.
func TestConcurrentSignInsAreAllListed(t *testing.T) {
	client := startRegistryValkey(t)
	svc := newRegistrySvc(t, &hooked{Client: client})
	ctx := context.Background()
	const rounds, workers, perWorker = 5, 8, 2 // 16 per account, under session.MaxDevices

	for r := range rounds {
		acc := fmt.Sprintf("acc-stress-%d", r)
		var wg sync.WaitGroup
		stop := make(chan struct{})
		for range 4 { // devices pages open
			go func() {
				for {
					select {
					case <-stop:
						return
					default:
						_, _ = svc.List(ctx, acc)
					}
				}
			}()
		}
		toks := make(chan string, workers*perWorker)
		for range workers {
			wg.Go(func() {
				for range perWorker {
					toks <- signIn(t, svc, acc)
				}
			})
		}
		wg.Wait()
		close(stop)
		close(toks)

		list, err := svc.List(ctx, acc)
		if err != nil || len(list) != workers*perWorker {
			t.Fatalf("round %d: %d sessions listed, want %d (%v)", r, len(list), workers*perWorker, err)
		}
		for tok := range toks {
			if _, err := svc.Authenticate(ctx, tok); err != nil {
				t.Fatalf("round %d: %v", r, err)
			}
		}
	}
}
