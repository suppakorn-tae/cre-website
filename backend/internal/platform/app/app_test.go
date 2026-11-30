package app

import (
	"bytes"
	"net/netip"
	"strings"
	"testing"

	"github.com/suppakorn-tae/cre-website/backend/internal/config"
	"github.com/suppakorn-tae/cre-website/backend/internal/platform/log"
)

func TestWarnNoTrustedProxies(t *testing.T) {
	var buf bytes.Buffer
	WarnNoTrustedProxies(config.API{}, log.New(&buf, "info"))
	out := buf.String()
	if !strings.Contains(out, `"level":"WARN"`) || !strings.Contains(out, "TRUSTED_PROXIES is empty") {
		t.Fatalf("an empty TRUSTED_PROXIES must warn: %q", out)
	}
}

func TestWarnNoTrustedProxiesSilentWhenSet(t *testing.T) {
	var buf bytes.Buffer
	cfg := config.API{TrustedProxies: []netip.Prefix{netip.MustParsePrefix("172.30.0.2/32")}}
	WarnNoTrustedProxies(cfg, log.New(&buf, "info"))
	if buf.Len() != 0 {
		t.Fatalf("no warning expected: %q", buf.String())
	}
}
