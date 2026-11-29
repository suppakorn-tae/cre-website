#!/bin/sh
# Log retention and shipping (ASVS V16.4.2, V16.4.3; ISO 8.15, gap G2).
# POSIX sh, no root: deploy/logs/setup.sh runs with --dry-run.
#   sh deploy/test/logs_test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
setup="$here/../logs/setup.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}
has() { if grep -qF -- "$2" "$work/out"; then ok "$1"; else fail "$1: no $2"; fi; }

# journald: kept on disk, for the retention asked, with a size cap.
sh "$setup" journald --retention-days 30 --max-size 500M --dry-run >"$work/out"
has "journal on disk" "Storage=persistent"
has "journal retention" "MaxRetentionSec=30day"
has "journal size cap" "SystemMaxUse=500M"
sh "$setup" journald --dry-run >"$work/out"
has "default retention is 90 days" "MaxRetentionSec=90day"
if sh "$setup" journald --retention-days soon --dry-run >/dev/null 2>&1; then
  fail "journald refuses a bad retention"
else
  ok "journald refuses a bad retention"
fi

# forward: TLS with the log host's certificate and name checked, a disk queue,
# and only the app's containers.
sh "$setup" forward --host logs.example.net --ca /etc/cre/log-ca.crt --dry-run >"$work/out"
has "forward over tls" 'StreamDriver="gtls" StreamDriverMode="1"'
has "forward checks the certificate and name" 'StreamDriverAuthMode="x509/name" StreamDriverPermittedPeers="logs.example.net"'
has "forward trusts the given ca" 'DefaultNetstreamDriverCAFile="/etc/cre/log-ca.crt"'
has "forward to port 6514 by default" 'target="logs.example.net" port="6514" protocol="tcp"'
has "forward keeps a disk queue" 'queue.type="LinkedList" queue.filename="cre-forward"'
has "forward retries forever" 'action.resumeRetryCount="-1"'
has "forward only the app's containers" 'if ($!CONTAINER_TAG startswith "cre.") then {'
if grep -qE 'anon|StreamDriverMode="0"|protocol="udp"' "$work/out"; then
  fail "forward never sends without checked TLS"
else
  ok "forward never sends without checked TLS"
fi
for bad in "--ca /x" "--host logs.example.net" "--host bad;host --ca /x" "--host h --port 65x --ca /x"; do
  # shellcheck disable=SC2086 # split the case into arguments on purpose
  if sh "$setup" forward $bad --dry-run >/dev/null 2>&1; then
    fail "forward refuses: $bad"
  else
    ok "forward refuses: $bad"
  fi
done
if sh "$setup" forward --host h --ca "$work/missing.crt" >/dev/null 2>&1; then
  fail "forward refuses a missing ca file"
else
  ok "forward refuses a missing ca file"
fi

# The receiver example accepts TLS only and writes root-only files.
r="$here/../logs/receiver.conf.example"
if grep -q 'StreamDriver.Mode="1"' "$r" && grep -q 'fileCreateMode="0600"' "$r"; then
  ok "receiver example: tls only, root-only files"
else
  fail "receiver example: tls only, root-only files"
fi

# With rsyslog on the machine and allowed to read the file, check the syntax.
sh "$setup" forward --host logs.example.net --ca /etc/ssl/certs/ca-certificates.crt --dry-run |
  sed '1d' >"$work/fwd.conf"
if command -v rsyslogd >/dev/null 2>&1 && rsyslogd -N1 -f "$work/fwd.conf" >"$work/n1" 2>&1; then
  ok "rsyslogd accepts the forward config"
elif command -v rsyslogd >/dev/null 2>&1 && ! grep -qiE 'could not open|permission denied|lmnsd_gtls|netstream' "$work/n1"; then
  fail "rsyslogd accepts the forward config: $(tail -n 3 "$work/n1")"
else
  echo "skip rsyslogd syntax check (no rsyslogd, no gtls driver, or it may not read the file here)"
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
