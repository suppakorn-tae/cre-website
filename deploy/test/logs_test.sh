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
# 0 would mean "no limit" to journald.
for days in 0 00; do
  if sh "$setup" journald --retention-days "$days" --dry-run >/dev/null 2>&1; then
    fail "journald refuses a retention of $days days"
  else
    ok "journald refuses a retention of $days days"
  fi
done
sh "$setup" journald --retention-days 1 --dry-run >"$work/out"
has "journald accepts one day" "MaxRetentionSec=1day"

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
for bad in "--ca /x" "--host logs.example.net" "--host bad;host --ca /x" "--host h --port 65x --ca /x" \
  "--host h --ca relative/ca.crt" "--host h --ca /etc/ca;bad.crt"; do
  # shellcheck disable=SC2086 # split the case into arguments on purpose
  if sh "$setup" forward $bad --dry-run >/dev/null 2>&1; then
    fail "forward refuses: $bad"
  else
    ok "forward refuses: $bad"
  fi
done
if sh "$setup" forward --host h --ca '/etc/ca"bad.crt' --dry-run >/dev/null 2>&1; then
  fail "forward refuses a quote in the ca path"
else
  ok "forward refuses a quote in the ca path"
fi
if sh "$setup" forward --host h --ca "$work/missing.crt" >/dev/null 2>&1; then
  fail "forward refuses a missing ca file"
else
  ok "forward refuses a missing ca file"
fi

# A real run (not --dry-run) with the paths pointed at a temp folder and
# systemctl and chown stubbed: it writes the file, creates the queue folder,
# is safe to run twice, and forward-off removes the file.
mkdir "$work/bin" "$work/etc"
printf '#!/bin/sh\necho "$*" >>"%s/systemctl.log"\n' "$work" >"$work/bin/systemctl"
printf '#!/bin/sh\nexit 0\n' >"$work/bin/chown"
chmod +x "$work/bin/systemctl" "$work/bin/chown"
printf 'cert\n' >"$work/ca.crt"
real() {
  PATH="$work/bin:$PATH" CRE_RSYSLOG_CONF="$work/etc/60-cre-forward.conf" CRE_JOURNALD_CONF="$work/etc/60-cre.conf" \
    CRE_RSYSLOG_QUEUE_DIR="$work/spool/rsyslog" sh "$setup" "$@" >"$work/real.out" 2>&1
}
if real forward --host logs.example.net --ca "$work/ca.crt"; then ok "forward runs for real"; else fail "forward runs for real: $(cat "$work/real.out")"; fi
if [ -s "$work/etc/60-cre-forward.conf" ]; then ok "forward writes the rsyslog file"; else fail "forward writes the rsyslog file"; fi
if [ -d "$work/spool/rsyslog" ]; then ok "forward creates the queue folder"; else fail "forward creates the queue folder"; fi
cp "$work/etc/60-cre-forward.conf" "$work/first.conf"
real forward --host logs.example.net --ca "$work/ca.crt"
if cmp -s "$work/first.conf" "$work/etc/60-cre-forward.conf"; then ok "forward twice gives the same file"; else fail "forward twice gives the same file"; fi
if [ "$(grep -c . "$work/etc/60-cre-forward.conf")" = "$(grep -c . "$work/first.conf")" ] && [ "$(grep -c 'action(type="omfwd"' "$work/etc/60-cre-forward.conf")" = 1 ]; then
  ok "forward twice leaves one forwarding action"
else
  fail "forward twice leaves one forwarding action"
fi
if [ "$(grep -c '^restart rsyslog' "$work/systemctl.log")" = 2 ]; then ok "forward restarts rsyslog on each run"; else fail "forward restarts rsyslog on each run: $(cat "$work/systemctl.log")"; fi
if real forward-off; then ok "forward-off runs"; else fail "forward-off runs: $(cat "$work/real.out")"; fi
if [ -e "$work/etc/60-cre-forward.conf" ]; then fail "forward-off removes the rsyslog file"; else ok "forward-off removes the rsyslog file"; fi
if real forward-off; then ok "forward-off is safe when forwarding is already off"; else fail "forward-off is safe when forwarding is already off: $(cat "$work/real.out")"; fi
if real journald --retention-days 7 && grep -q 'MaxRetentionSec=7day' "$work/etc/60-cre.conf"; then ok "journald writes its file for real"; else fail "journald writes its file for real"; fi

# The receiver example accepts TLS only and writes root-only files, and it
# says plainly that it accepts any client that reaches the port.
r="$here/../logs/receiver.conf.example"
if grep -q '^# WARNING' "$r" && grep -q 'Allow 6514/tcp from' "$r"; then
  ok "receiver example warns that it accepts any client"
else
  fail "receiver example warns that it accepts any client"
fi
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
