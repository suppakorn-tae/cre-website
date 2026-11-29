package secretenv_test

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/suppakorn-tae/cre-website/backend/internal/platform/secretenv"
)

// fakeEnv is an in-memory environment over real files in a temp dir.
func fakeEnv(vars map[string]string) secretenv.Env {
	return secretenv.Env{
		Lookup: func(k string) (string, bool) { v, ok := vars[k]; return v, ok },
		Set: func(k, v string) error {
			vars[k] = v
			return nil
		},
		ReadFile: os.ReadFile,
	}
}

func write(t *testing.T, name, content string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestLoadReadsTheFileAndDropsTheNewline(t *testing.T) {
	vars := map[string]string{
		"SESSION_SECRET_FILE": write(t, "s", "s3cr3t-value\n"),
		"DATABASE_URL_FILE":   write(t, "d", "postgres://u:p@db/cre\r\n"),
	}
	if err := secretenv.Load(fakeEnv(vars), "SESSION_SECRET", "DATABASE_URL", "SMTP_PASSWORD"); err != nil {
		t.Fatal(err)
	}
	if vars["SESSION_SECRET"] != "s3cr3t-value" || vars["DATABASE_URL"] != "postgres://u:p@db/cre" { //nolint:gosec // G101: test fixture
		t.Fatalf("got %q and %q", vars["SESSION_SECRET"], vars["DATABASE_URL"])
	}
	if _, ok := vars["SMTP_PASSWORD"]; ok {
		t.Fatal("SMTP_PASSWORD was set without a _FILE variable")
	}
}

func TestLoadKeepsAPlainVariable(t *testing.T) {
	vars := map[string]string{"SMTP_PASSWORD": "plain"}
	if err := secretenv.Load(fakeEnv(vars), "SMTP_PASSWORD"); err != nil {
		t.Fatal(err)
	}
	if vars["SMTP_PASSWORD"] != "plain" {
		t.Fatalf("got %q", vars["SMTP_PASSWORD"])
	}
}

// Compose mounts no file for a secret whose variable is empty, and an empty
// one for some sources: both mean "not set".
func TestLoadLeavesAMissingOrEmptyFileUnset(t *testing.T) {
	vars := map[string]string{
		"SMTP_PASSWORD_FILE":        write(t, "e", "\n"),
		"GOOGLE_CLIENT_SECRET_FILE": filepath.Join(t.TempDir(), "missing"),
	}
	if err := secretenv.Load(fakeEnv(vars), "SMTP_PASSWORD", "GOOGLE_CLIENT_SECRET"); err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{"SMTP_PASSWORD", "GOOGLE_CLIENT_SECRET"} {
		if _, ok := vars[k]; ok {
			t.Errorf("%s was set", k)
		}
	}
}

func TestLoadRefusesBothAndUnreadable(t *testing.T) {
	vars := map[string]string{
		"SESSION_SECRET":      "from-env",
		"SESSION_SECRET_FILE": write(t, "s", "from-file"),
		// A directory exists but cannot be read as a file.
		"VALKEY_PASSWORD_FILE": t.TempDir(),
	}
	err := secretenv.Load(fakeEnv(vars), "SESSION_SECRET", "VALKEY_PASSWORD")
	if err == nil {
		t.Fatal("want an error")
	}
	msg := err.Error()
	for _, want := range []string{"SESSION_SECRET and SESSION_SECRET_FILE are both set", "VALKEY_PASSWORD_FILE: cannot read"} {
		if !strings.Contains(msg, want) {
			t.Errorf("error %q lacks %q", msg, want)
		}
	}
	if strings.Contains(msg, "from-file") || strings.Contains(msg, "from-env") {
		t.Errorf("error %q shows a secret value", msg)
	}
	if vars["SESSION_SECRET"] != "from-env" {
		t.Errorf("SESSION_SECRET changed to %q", vars["SESSION_SECRET"])
	}
}

func TestNamesAreOnlySecrets(t *testing.T) {
	for _, n := range secretenv.Names {
		if strings.HasSuffix(n, "_FILE") {
			t.Errorf("%s ends in _FILE", n)
		}
	}
}
