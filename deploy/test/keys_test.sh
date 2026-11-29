#!/bin/sh
# Tests for the internal credentials (ASVS V13.2.1, V13.2.2): the `keys`
# service script and the Valkey ACL it feeds. POSIX sh, no docker: stubs for
# chown and the Valkey image entrypoint sit first on PATH.
#   sh deploy/test/keys_test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
init="$here/../compose/init"
work=$(mktemp -d)
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}
same() { if [ "$(cat "$2")" = "$(cat "$3")" ]; then ok "$1"; else fail "$1"; fi; }
differ() { if [ "$(cat "$2")" != "$(cat "$3")" ]; then ok "$1"; else fail "$1"; fi; }

mkdir "$work/bin"
cat >"$work/bin/chown" <<'EOF'
#!/bin/sh
echo "$*" >>"$CHOWN_LOG"
EOF
cat >"$work/bin/docker-entrypoint.sh" <<'EOF'
#!/bin/sh
echo "$*" >"$ENTRY_LOG"
EOF
chmod +x "$work/bin/chown" "$work/bin/docker-entrypoint.sh"
export PATH="$work/bin:$PATH" CHOWN_LOG="$work/chown.log" ENTRY_LOG="$work/entry.log"

k="$work/keys"
run_keys() { KEYS_DIR="$k" sh "$init/keys.sh" "$@" >"$work/out" 2>&1; }

# ---- keys.sh
if run_keys; then ok "keys runs"; else fail "keys runs: $(cat "$work/out")"; fi
for f in api/valkey_password api/s3_access_key api/s3_secret_key \
  worker/valkey_password worker/s3_access_key worker/s3_secret_key worker/gotenberg_password \
  valkey/api_password valkey/worker_password gotenberg/password \
  s3-init/app_access_key s3-init/app_secret_key s3-init/mirror_access_key s3-init/mirror_secret_key \
  backup/s3_access_key backup/s3_secret_key; do
  if [ -s "$k/$f" ] && grep -Eqx '[0-9a-f]{20,48}' "$k/$f"; then ok "$f is random hex"; else fail "$f is random hex"; fi
done
perm=$(stat -c %a "$k/api/valkey_password")
if [ "$perm" = 400 ]; then ok "copies are mode 400"; else fail "copies are mode 400: $perm"; fi
same "valkey checks the api password" "$k/api/valkey_password" "$k/valkey/api_password"
same "valkey checks the worker password" "$k/worker/valkey_password" "$k/valkey/worker_password"
differ "api and worker have their own valkey passwords" "$k/api/valkey_password" "$k/worker/valkey_password"
same "gotenberg checks the worker password" "$k/worker/gotenberg_password" "$k/gotenberg/password"
same "s3-init makes the app key the api uses" "$k/api/s3_secret_key" "$k/s3-init/app_secret_key"
same "backup gets the mirror key" "$k/backup/s3_secret_key" "$k/s3-init/mirror_secret_key"
differ "the mirror key is not the app key" "$k/backup/s3_access_key" "$k/api/s3_access_key"
if grep -qx "10001 $k/api/.valkey_password.tmp" "$CHOWN_LOG" && grep -qx "1001 $k/gotenberg/.password.tmp" "$CHOWN_LOG" &&
  grep -qx "999 $k/backup/.s3_secret_key.tmp" "$CHOWN_LOG" && grep -qx "999 $k/valkey" "$CHOWN_LOG" && grep -qx "0 $k/caddy/ca" "$CHOWN_LOG"; then
  ok "each folder belongs to its service's user"
else
  fail "each folder belongs to its service's user: $(head -c 300 "$CHOWN_LOG")"
fi
if grep -q -- "$(cat "$k/api/valkey_password")" "$work/out"; then fail "keys prints a secret"; else ok "keys prints no secret"; fi

cp "$k/api/valkey_password" "$work/before"
run_keys
same "a second run changes nothing" "$work/before" "$k/api/valkey_password"
if grep -q "nothing changed" "$work/out"; then ok "a second run says so"; else fail "a second run says so: $(cat "$work/out")"; fi
run_keys rotate
differ "rotate makes a new password" "$work/before" "$k/api/valkey_password"
same "rotate keeps the copies in step" "$k/api/valkey_password" "$k/valkey/api_password"
if run_keys bogus; then fail "keys refuses an unknown argument"; else ok "keys refuses an unknown argument"; fi

# ---- internal TLS (ASVS V12.3.1, V12.3.3, V12.3.4)
ca="$k/api/ca/ca.crt"
for s in api web db valkey gotenberg; do
  crt="$k/$s/tls/tls.crt"
  if openssl verify -CAfile "$ca" "$crt" >/dev/null 2>&1; then ok "$s certificate is signed by the CA"; else
    fail "$s certificate is signed by the CA"
  fi
  if openssl x509 -in "$crt" -noout -ext subjectAltName 2>/dev/null | grep -qx "    DNS:$s"; then
    ok "$s certificate names only $s"
  else
    fail "$s certificate names only $s"
  fi
  if [ "$(stat -c %a "$k/$s/tls/tls.key")" = 400 ]; then ok "$s key is mode 400"; else fail "$s key is mode 400"; fi
done
if openssl verify -CAfile "$ca" "$k/rustfs/tls/rustfs_cert.pem" >/dev/null 2>&1 && [ -s "$k/rustfs/tls/rustfs_key.pem" ]; then
  ok "rustfs gets its certificate under the names it looks for"
else
  fail "rustfs gets its certificate under the names it looks for"
fi
for s in api worker web caddy migrate valkey gotenberg rustfs s3-init backup; do
  if cmp -s "$ca" "$k/$s/ca/ca.crt"; then ok "$s gets the CA certificate"; else fail "$s gets the CA certificate"; fi
done
for s in worker caddy migrate s3-init backup; do
  if [ -e "$k/$s/tls" ]; then fail "$s (a client only) gets no server key"; else ok "$s (a client only) gets no server key"; fi
done
if find "$k" -path "$k/.master" -prune -o -name 'ca.key' -print | grep -q .; then
  fail "the CA key stays in the master folder"
else
  ok "the CA key stays in the master folder"
fi
# The name constraint: even with the CA key, a certificate for another name
# does not verify.
m="$k/.master/tls/ca"
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=evil" \
  -keyout "$work/evil.key" -out "$work/evil.csr" 2>/dev/null
printf 'subjectAltName=DNS:accounts.google.com\n' >"$work/evil.ext"
openssl x509 -req -in "$work/evil.csr" -CA "$m/ca.crt" -CAkey "$m/ca.key" -set_serial 7 -days 1 \
  -extfile "$work/evil.ext" -out "$work/evil.crt" 2>/dev/null
if openssl verify -CAfile "$ca" "$work/evil.crt" >/dev/null 2>&1; then
  fail "the CA cannot vouch for an outside name"
else
  ok "the CA cannot vouch for an outside name"
fi
cp "$k/api/tls/tls.crt" "$work/crt-before"
run_keys
same "a second run keeps the certificates" "$work/crt-before" "$k/api/tls/tls.crt"
run_keys rotate-tls
differ "rotate-tls makes new certificates" "$work/crt-before" "$k/api/tls/tls.crt"
if openssl verify -CAfile "$k/web/ca/ca.crt" "$k/api/tls/tls.crt" >/dev/null 2>&1; then
  ok "after rotate-tls the new CA signs the new certificates"
else
  fail "after rotate-tls the new CA signs the new certificates"
fi

# ---- valkey-start.sh
run="$work/run"
if VALKEY_KEYS_DIR="$k/valkey" VALKEY_RUN_DIR="$run" sh "$init/valkey-start.sh" --appendonly yes \
  >"$work/out" 2>&1; then
  ok "valkey-start runs"
else
  fail "valkey-start runs: $(cat "$work/out")"
fi
acl="$run/users.acl"
has() { if grep -qE -- "$2" "$acl"; then ok "acl: $1"; else fail "acl: $1: no line matches $2"; fi; }
has "no anonymous user" '^user default off '
has "api user, hashed password, no admin or dangerous commands" \
  "^user api on #$(printf '%s' "$(cat "$k/valkey/api_password")" | sha256sum | cut -d' ' -f1) .* -@admin -@dangerous$"
has "worker only on the queue keys and channels" '^user worker on #[0-9a-f]{64} resetkeys ~asynq:\* resetchannels &asynq:\* '
has "health check user may only PING" '^user healthcheck on #[0-9a-f]{64} resetkeys resetchannels -@all \+ping$'
if grep -q -- "$(cat "$k/valkey/api_password")" "$acl"; then fail "acl holds a plain password"; else ok "acl holds hashes only"; fi
if [ "$(cat "$ENTRY_LOG")" = "valkey-server --aclfile $acl --appendonly yes" ]; then
  ok "valkey starts through the image entrypoint with the acl"
else
  fail "valkey starts through the image entrypoint with the acl: $(cat "$ENTRY_LOG")"
fi
chmod u+w "$k/valkey"
rm "$k/valkey/worker_password"
if VALKEY_KEYS_DIR="$k/valkey" VALKEY_RUN_DIR="$run" sh "$init/valkey-start.sh" >"$work/out" 2>&1; then
  fail "valkey-start refuses a missing password"
else
  ok "valkey-start refuses a missing password"
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
