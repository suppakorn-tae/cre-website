package queue_test

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/suppakorn-tae/cre-website/backend/internal/adapter/queue"
)

func TestEnqueueValidation(t *testing.T) {
	c, err := queue.NewClient("redis://127.0.0.1:1/0")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = c.Close() }()
	if err := c.Enqueue(context.Background(), "report:pdf", nil, "other"); !errors.Is(err, queue.ErrUnknownQueue) {
		t.Fatalf("got %v", err)
	}
	if err := c.Enqueue(context.Background(), "", nil, queue.Reports); err == nil {
		t.Fatal("want error for empty kind")
	}
}

// A typo in VALKEY_ADDR must not put the password in the error (and so the log).
func TestRedisOptBadURLDoesNotLeakThePassword(t *testing.T) {
	const secret = "s3cr3tpassw0rd" //nolint:gosec // G101: test fixture
	_, err := queue.RedisOpt("redis://worker:" + secret + "@valkey:6379 x")
	if err == nil {
		t.Fatal("want error")
	}
	if strings.Contains(err.Error(), secret) {
		t.Fatalf("password in error: %v", err)
	}
}

// The ACL user name must survive: asynq's own parser drops it, and the client
// then signs in to the disabled default user (ASVS V13.2.1).
func TestRedisOptKeepsTheUser(t *testing.T) {
	ro, err := queue.RedisOpt("rediss://worker:p%40ss@valkey:6379/2") //nolint:gosec // G101: test fixture
	if err != nil {
		t.Fatal(err)
	}
	if ro.Username != "worker" || ro.Password != "p@ss" || ro.Addr != "valkey:6379" || ro.DB != 2 {
		t.Fatalf("got user %q password %q addr %q db %d", ro.Username, ro.Password, ro.Addr, ro.DB)
	}
	if ro.TLSConfig == nil || ro.TLSConfig.ServerName != "valkey" {
		t.Fatalf("rediss must turn on TLS for valkey, got %+v", ro.TLSConfig)
	}
	ro, err = queue.RedisOpt("redis://valkey:6379")
	if err != nil || ro.Username != "" || ro.Password != "" || ro.TLSConfig != nil {
		t.Fatalf("no user: got %+v, %v", ro, err)
	}
}

func TestNewServerValidation(t *testing.T) {
	url := "redis://127.0.0.1:1/0"
	cases := map[string]queue.ServerConfig{
		"no queues": {RedisURL: url},
		"zero":      {RedisURL: url, Concurrency: map[string]int{queue.Reports: 0}},
		"unknown":   {RedisURL: url, Concurrency: map[string]int{"x": 1}},
		"bad url":   {RedisURL: "://", Concurrency: queue.DefaultConcurrency()},
	}
	for name, cfg := range cases {
		if _, err := queue.NewServer(cfg); err == nil {
			t.Errorf("%s: want error", name)
		}
	}
	if got := queue.DefaultConcurrency()[queue.Maintenance]; got <= 0 {
		t.Fatalf("maintenance concurrency %d", got)
	}
	if _, err := queue.NewServer(queue.ServerConfig{RedisURL: url, Concurrency: queue.DefaultConcurrency()}); err != nil {
		t.Fatalf("valid config: %v", err)
	}
}
