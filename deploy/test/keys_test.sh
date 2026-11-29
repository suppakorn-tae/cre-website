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
cp "$k/api/s3_access_key" "$work/ak_before"
cp "$k/backup/s3_access_key" "$work/mak_before"
cp "$k/api/s3_secret_key" "$work/sk_before"
run_keys rotate
differ "rotate makes a new password" "$work/before" "$k/api/valkey_password"
same "rotate keeps the copies in step" "$k/api/valkey_password" "$k/valkey/api_password"
differ "rotate makes a new s3 secret" "$work/sk_before" "$k/api/s3_secret_key"
# A new access key would leave the old RustFS user valid after a rotation.
same "rotate keeps the app s3 access key" "$work/ak_before" "$k/api/s3_access_key"
same "rotate keeps the mirror s3 access key" "$work/mak_before" "$k/backup/s3_access_key"
same "s3-init sees the same app access key" "$k/api/s3_access_key" "$k/s3-init/app_access_key"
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
# A name constraint limits only the name types it lists: a certificate with
# an IP, email or URI name (next to an allowed DNS name) must not verify either.
for san in "DNS:api,IP:10.0.0.5" "DNS:api,IP:::1" "DNS:api,email:ops@example.com" "DNS:api,URI:https://example.com/x" "IP:10.0.0.5"; do
  printf 'subjectAltName=%s\n' "$san" >"$work/evil.ext"
  openssl x509 -req -in "$work/evil.csr" -CA "$m/ca.crt" -CAkey "$m/ca.key" -set_serial 8 -days 1 \
    -extfile "$work/evil.ext" -out "$work/evil.crt" 2>/dev/null
  if openssl verify -CAfile "$ca" "$work/evil.crt" >/dev/null 2>&1; then
    fail "the CA cannot vouch for $san"
  else
    ok "the CA cannot vouch for $san"
  fi
done
printf 'subjectAltName=DNS:api\n' >"$work/evil.ext"
openssl x509 -req -in "$work/evil.csr" -CA "$m/ca.crt" -CAkey "$m/ca.key" -set_serial 9 -days 1 \
  -extfile "$work/evil.ext" -out "$work/evil.crt" 2>/dev/null
if openssl verify -CAfile "$ca" "$work/evil.crt" >/dev/null 2>&1; then
  ok "the CA still vouches for a service name"
else
  fail "the CA still vouches for a service name"
fi
# A crash between the two moves that replace the CA leaves a key that does not
# match the certificate; the next run makes a new CA instead of stopping.
cp "$m/ca.crt" "$work/ca-before"
openssl req -x509 -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 5 -subj "/CN=other" \
  -keyout "$m/ca.key" -out "$work/other.crt" 2>/dev/null
if run_keys; then ok "keys heals a CA key that does not match its certificate"; else fail "keys heals a mismatched CA key: $(cat "$work/out")"; fi
differ "the healed CA is a new one" "$work/ca-before" "$m/ca.crt"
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

# ---- web/server-tls.mjs: both variables or neither (it must not fall back to
# plain HTTP when one is missing)
preload="$here/../../web/server-tls.mjs"
if command -v node >/dev/null 2>&1; then
  crt="$k/api/tls/tls.crt"
  key="$k/api/tls/tls.key"
  if WEB_TLS_CERT_FILE="$crt" node "$preload" >/dev/null 2>&1; then fail "server-tls stops with only the certificate set"; else ok "server-tls stops with only the certificate set"; fi
  if WEB_TLS_KEY_FILE="$key" node "$preload" >/dev/null 2>&1; then fail "server-tls stops with only the key set"; else ok "server-tls stops with only the key set"; fi
  if node "$preload" >/dev/null 2>&1; then ok "server-tls does nothing with neither set"; else fail "server-tls does nothing with neither set"; fi
  if WEB_TLS_CERT_FILE="$crt" WEB_TLS_KEY_FILE="$key" node "$preload" >/dev/null 2>&1; then ok "server-tls loads with both set"; else fail "server-tls loads with both set"; fi
else
  echo "skip server-tls (no node)"
fi

# ---- s3-init.sh, against a stub curl that records what it is asked
cat >"$work/bin/curl" <<'EOF'
#!/bin/sh
# Stub for the RustFS admin and S3 API. Status: 403 for a listing without a
# prefix and for the bucket probe, 200 otherwise. A request body goes to
# $S3_LOG.data.<number of requests before this one>.
out=/dev/null
method=GET
url=
n=$(wc -l <"$S3_LOG")
while [ $# -gt 0 ]; do
  case $1 in
    -o) out=$2; shift 2 ;;
    -X) method=$2; shift 2 ;;
    --data-binary) cp "${2#@}" "$S3_LOG.data.$n"; shift 2 ;;
    http*) url=$1; shift ;;
    *) shift ;;
  esac
done
cat >/dev/null
echo "$method $url" >>"$S3_LOG"
case $url in
  */list-users) cat "$S3_USERS" >"$out" ;;
  *) : >"$out" ;;
esac
if [ "$method" = DELETE ] && [ -n "${S3_FAIL_DELETE:-}" ]; then
  echo 500
  exit 0
fi
case $url in
  *list-type=2*) case $url in *prefix=*) echo 200 ;; *) echo 403 ;; esac ;;
  *-s3-init-probe) echo 403 ;;
  *) echo 200 ;;
esac
EOF
chmod +x "$work/bin/curl"
export S3_LOG="$work/s3.log" S3_USERS="$work/s3.users"
sec="$work/rootsec"
mkdir "$sec"
printf rootak >"$sec/s3_root_access_key"
printf rootsk >"$sec/s3_root_secret_key"
run_s3() {
  : >"$S3_LOG"
  S3_BUCKET=cre S3_REGION=us-east-1 S3_INIT_ENDPOINT=http://rustfs:9000 S3_INIT_SECRETS_DIR="$sec" \
    S3_INIT_KEYS_DIR="$k/s3-init" sh "$init/s3-init.sh" >"$work/out" 2>&1
}
app_ak=$(cat "$k/s3-init/app_access_key")
mir_ak=$(cat "$k/s3-init/mirror_access_key")
printf '{"%s":{"policyName":"cre-app","status":"enabled"},"%s":{"policyName":"cre-mirror","status":"enabled"},"oldapp1":{"policyName":"cre-app","status":"enabled","updatedAt":"x"},"oldmir1":{"status":"enabled"},"rootak":{"status":"enabled"},"odd+key&1":{"status":"enabled"}}' \
  "$app_ak" "$mir_ak" >"$S3_USERS"
if run_s3; then ok "s3-init runs"; else fail "s3-init runs: $(cat "$work/out")"; fi
removed=$(grep -c '^DELETE .*remove-user' "$S3_LOG")
if grep -q 'DELETE .*remove-user?accessKey=oldapp1$' "$S3_LOG" && grep -q 'DELETE .*remove-user?accessKey=oldmir1$' "$S3_LOG" && [ "$removed" = 3 ]; then
  ok "s3-init removes the users it did not set, and only those"
else
  fail "s3-init removes the users it did not set: $(cat "$S3_LOG")"
fi
if grep -q 'remove-user?accessKey=rootak$' "$S3_LOG"; then fail "s3-init never removes the root key"; else ok "s3-init never removes the root key"; fi
if grep -q 'DELETE .*remove-user?accessKey=odd%2Bkey%261$' "$S3_LOG"; then
  ok "s3-init encodes the access key in the remove call"
else
  fail "s3-init encodes the access key in the remove call: $(grep DELETE "$S3_LOG")"
fi
if S3_FAIL_DELETE=1 run_s3; then fail "s3-init exits non-zero when a user cannot be removed"; else ok "s3-init exits non-zero when a user cannot be removed"; fi
if grep -q 'remove user' "$work/out"; then ok "s3-init says which removal failed"; else fail "s3-init says which removal failed: $(cat "$work/out")"; fi
printf '{}' >"$S3_USERS"
run_s3
if grep -q 'remove-user' "$S3_LOG"; then fail "s3-init removes nothing from an empty list"; else ok "s3-init removes nothing from an empty list"; fi
if grep -q "set-user-or-group-policy?policyName=cre-app&userOrGroup=$app_ak" "$S3_LOG"; then ok "s3-init attaches cre-app to the app key"; else fail "s3-init attaches cre-app"; fi
pol=$(grep -n 'add-canned-policy?name=cre-app' "$S3_LOG" | cut -d: -f1)
polfile="$S3_LOG.data.$((pol - 1))"
if [ -n "$pol" ] && tr -d '\n' <"$polfile" | grep -q '"s3:ListBucket"\],"Resource":\["arn:aws:s3:::cre"\],"Condition":{"StringLike":{"s3:prefix":\["reports","reports/\*","exports","exports/\*"\]}}}'; then
  ok "cre-app may list only under reports/ and exports/"
else
  fail "cre-app may list only under reports/ and exports/: $(head -c 600 "$polfile" 2>&1)"
fi
mpol=$(grep -n 'add-canned-policy?name=cre-mirror' "$S3_LOG" | cut -d: -f1)
if [ -n "$mpol" ] && tr -d '\n' <"$S3_LOG.data.$((mpol - 1))" | grep -q '"s3:prefix":\["reports","reports/\*"\]'; then
  ok "cre-mirror may list only under reports/"
else
  fail "cre-mirror may list only under reports/"
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
