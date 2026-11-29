// Package secretenv reads secrets from files, so they need not sit in the
// process environment. For each secret NAME, a variable NAME_FILE that holds
// a path (compose mounts secrets at /run/secrets/<name>) makes the process
// read the value from that file. The rest of the code keeps reading NAME.
package secretenv

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"regexp"
	"strings"
)

// Names are the secrets that may come from a file. Only these: a variable
// such as TLS_CERT_FILE is a path the program reads itself, not a secret.
var Names = []string{
	"DATABASE_URL",
	"APP_DB_PASSWORD",
	"SESSION_SECRET",
	"VALKEY_PASSWORD",
	// The access key is not secret by itself, but it comes in the same
	// folder as its secret key.
	"S3_ACCESS_KEY",
	"S3_SECRET_KEY",
	"SMTP_PASSWORD",
	"GOOGLE_CLIENT_SECRET",
	"GOTENBERG_PASSWORD",
}

// Env is the part of the process environment Load uses; OS fits.
type Env struct {
	Lookup   func(key string) (string, bool)
	Set      func(key, value string) error
	ReadFile func(path string) ([]byte, error)
}

// OS is the real process environment and file system.
var OS = Env{Lookup: os.LookupEnv, Set: os.Setenv, ReadFile: os.ReadFile}

// Load sets each name from the file in name_FILE, when that is set. A trailing
// newline is dropped. A missing or empty file leaves NAME unset, as an empty
// variable would: compose mounts no file for a secret whose variable is empty,
// such as SMTP_PASSWORD with Mailpit. The config loader then decides whether
// NAME is required. Load reports every problem at once: both NAME and
// NAME_FILE set, or a file that exists but cannot be read. Error messages name
// the variable and the path, never the value.
func Load(env Env, names ...string) error {
	var errs []error
	for _, name := range names {
		path, ok := env.Lookup(name + "_FILE")
		if !ok || path == "" {
			continue
		}
		if v, ok := env.Lookup(name); ok && v != "" {
			errs = append(errs, fmt.Errorf("%s and %s_FILE are both set: set only one", name, name))
			continue
		}
		b, err := env.ReadFile(path)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			errs = append(errs, fmt.Errorf("%s_FILE: cannot read %s: %w", name, path, unwrapPath(err)))
			continue
		}
		v := strings.TrimRight(string(b), "\r\n")
		if v == "" {
			continue
		}
		if err := env.Set(name, v); err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", name, err))
		}
	}
	return errors.Join(errs...)
}

// credentialsInURL matches the user:password part of a URL (after "//", up to
// the last "@" before a space or quote), in a plain or quoted error text.
var credentialsInURL = regexp.MustCompile(`//[^\s"]*@`)

// RedactURL hides the user and password of a URL in the text of a parse error.
// net/url and the Redis clients quote the whole URL in their errors, and a
// typo in VALKEY_ADDR would then put the password in the log. The result has
// the text only: it does not wrap err, so errors.Is and errors.As no longer see
// the cause. A nil error stays nil.
func RedactURL(err error) error {
	if err == nil {
		return nil
	}
	return errors.New(credentialsInURL.ReplaceAllString(err.Error(), "//[redacted]@"))
}

// unwrapPath drops the *PathError wrapper, whose text repeats the path.
func unwrapPath(err error) error {
	var pe *os.PathError
	if errors.As(err, &pe) {
		return pe.Err
	}
	return err
}
