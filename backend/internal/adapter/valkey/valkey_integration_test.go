package valkey_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/testcontainers/testcontainers-go"
	"github.com/testcontainers/testcontainers-go/wait"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/valkey"
)

func startValkey(t *testing.T) *valkey.Client {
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

func TestStateStore(t *testing.T) {
	c := startValkey(t)
	ctx := context.Background()

	if err := c.Check(ctx); err != nil {
		t.Fatalf("check: %v", err)
	}
	if _, err := c.Get(ctx, "missing"); !errors.Is(err, valkey.ErrNotFound) {
		t.Fatalf("get missing: %v", err)
	}

	if err := c.Set(ctx, "a", []byte("1"), time.Minute); err != nil {
		t.Fatal(err)
	}
	if v, err := c.Get(ctx, "a"); err != nil || string(v) != "1" {
		t.Fatalf("get: %q %v", v, err)
	}
	if err := c.Del(ctx, "a", "nope"); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Get(ctx, "a"); !errors.Is(err, valkey.ErrNotFound) {
		t.Fatalf("after del: %v", err)
	}

	if err := c.Set(ctx, "short", []byte("x"), 200*time.Millisecond); err != nil {
		t.Fatal(err)
	}
	time.Sleep(400 * time.Millisecond)
	if _, err := c.Get(ctx, "short"); !errors.Is(err, valkey.ErrNotFound) {
		t.Fatalf("expired key still present: %v", err)
	}

	ok, err := c.SetNX(ctx, "lock", []byte("me"), time.Minute)
	if err != nil || !ok {
		t.Fatalf("setnx first: %v %v", ok, err)
	}
	ok, err = c.SetNX(ctx, "lock", []byte("you"), time.Minute)
	if err != nil || ok {
		t.Fatalf("setnx second: %v %v", ok, err)
	}
}

func TestIncrSetsTTLOnce(t *testing.T) {
	c := startValkey(t)
	ctx := context.Background()

	for want := int64(1); want <= 3; want++ {
		got, err := c.Incr(ctx, "n", time.Second)
		if err != nil || got != want {
			t.Fatalf("incr: %d %v, want %d", got, err, want)
		}
	}
	time.Sleep(1500 * time.Millisecond)
	got, err := c.Incr(ctx, "n", time.Minute)
	if err != nil || got != 1 {
		t.Fatalf("counter did not expire: %d %v", got, err)
	}
}

func TestRegistryOps(t *testing.T) {
	c := startValkey(t)
	ctx := context.Background()

	// MGet: nil for a missing key, in key order.
	if err := c.Set(ctx, "k1", []byte("one"), time.Minute); err != nil {
		t.Fatal(err)
	}
	vals, err := c.MGet(ctx, "k1", "missing")
	if err != nil || len(vals) != 2 || string(vals[0]) != "one" || vals[1] != nil {
		t.Fatalf("mget: %q %v", vals, err)
	}

	// SetXX never recreates a deleted key.
	if ok, err := c.SetXX(ctx, "k1", []byte("two"), time.Minute); err != nil || !ok {
		t.Fatalf("setxx existing: %v %v", ok, err)
	}
	if err := c.Del(ctx, "k1"); err != nil {
		t.Fatal(err)
	}
	if ok, err := c.SetXX(ctx, "k1", []byte("three"), time.Minute); err != nil || ok {
		t.Fatalf("setxx after delete: %v %v", ok, err)
	}
	if _, err := c.Get(ctx, "k1"); !errors.Is(err, valkey.ErrNotFound) {
		t.Fatalf("setxx recreated the key: %v", err)
	}

	// HSet keeps the longest expiry: a short ttl after a long one does not
	// cut it, a long one after a short one extends it.
	if err := c.HSet(ctx, "h", "a", []byte("1"), time.Minute); err != nil {
		t.Fatal(err)
	}
	if err := c.HSet(ctx, "h", "b", []byte("2"), time.Second); err != nil {
		t.Fatal(err)
	}
	if err := c.HSet(ctx, "h2", "a", []byte("1"), time.Second); err != nil {
		t.Fatal(err)
	}
	if err := c.HSet(ctx, "h2", "b", []byte("2"), time.Minute); err != nil {
		t.Fatal(err)
	}
	if err := c.HSet(ctx, "h3", "a", []byte("1"), time.Second); err != nil {
		t.Fatal(err)
	}
	time.Sleep(1500 * time.Millisecond)
	for _, k := range []string{"h", "h2"} {
		m, err := c.HGetAll(ctx, k)
		if err != nil || len(m) != 2 || string(m["a"]) != "1" || string(m["b"]) != "2" {
			t.Fatalf("%s: %q %v", k, m, err)
		}
	}
	if m, err := c.HGetAll(ctx, "h3"); err != nil || len(m) != 0 {
		t.Fatalf("h3 did not expire: %q %v", m, err)
	}

	if err := c.HDel(ctx, "h", "a", "nope"); err != nil {
		t.Fatal(err)
	}
	if m, _ := c.HGetAll(ctx, "h"); len(m) != 1 || m["b"] == nil {
		t.Fatalf("after hdel: %q", m)
	}
	if err := c.HSet(ctx, "h", "x", nil, 0); !errors.Is(err, valkey.ErrInvalidTTL) {
		t.Fatalf("hset without ttl: %v", err)
	}
}

func TestPubSub(t *testing.T) {
	c := startValkey(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	msgs, stop, err := c.Subscribe(ctx, "inv")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = stop() }()

	if err := c.Publish(ctx, "inv", []byte("catalogue")); err != nil {
		t.Fatal(err)
	}
	select {
	case m := <-msgs:
		if m.Channel != "inv" || string(m.Payload) != "catalogue" {
			t.Fatalf("got %+v", m)
		}
	case <-ctx.Done():
		t.Fatal("no message")
	}
}
