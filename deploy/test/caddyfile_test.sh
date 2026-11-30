#!/bin/sh
# Security headers in the Caddyfiles (IO-264). POSIX sh.
#   sh deploy/test/caddyfile_test.sh
# With docker on PATH it also parses both files with Caddy itself.
set -u
here=$(cd "$(dirname "$0")" && pwd)
compose="$here/../compose"
prod="$compose/Caddyfile.prod"
dev="$compose/Caddyfile"
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# has <file> <name> <fixed line>: the trimmed line is in the file.
has() {
  if sed 's/^[[:space:]]*//' "$1" | grep -qxF -- "$3"; then ok "$2"; else fail "$2: lacks $3"; fi
}
# lacks <file> <name> <pattern>
lacks() {
  if grep -qE -- "$3" "$1"; then fail "$2: has $3"; else ok "$2"; fi
}

api_match='@api path /api/v*'
api_csp="header @api Content-Security-Policy \"default-src 'none'; frame-ancestors 'none'\""

for f in "$prod" "$dev"; do
  n=$(basename "$f")
  has "$f" "$n nosniff" 'X-Content-Type-Options "nosniff"'
  has "$f" "$n referrer" 'Referrer-Policy "strict-origin-when-cross-origin"'
  has "$f" "$n frame-options" 'X-Frame-Options "DENY"'
  has "$f" "$n permissions" 'Permissions-Policy "camera=(), microphone=(), geolocation=(), payment=()"'
  has "$f" "$n coop" 'Cross-Origin-Opener-Policy "same-origin"'
  has "$f" "$n api matcher" "$api_match"
  has "$f" "$n api csp" "$api_csp"
  # ASVS V14.3.2: api responses are not cached, unless the api says otherwise.
  has "$f" "$n api no-store" 'header @api ?Cache-Control "no-store"'
  # ASVS V3.4.6: a response without a policy (static files) still cannot be
  # framed. "?" only fills in a missing header.
  has "$f" "$n frame-ancestors default" "header ?Content-Security-Policy \"frame-ancestors 'none'\""
  # The page CSP needs a per-request nonce, so only the web app may send it:
  # besides the api policy, Caddy may only fill in the frame-ancestors default.
  if [ "$(grep 'Content-Security-Policy' "$f" | grep -vcF -e "$api_csp" -e 'header ?Content-Security-Policy')" = 0 ]; then
    ok "$n no page csp in caddy"
  else
    fail "$n no page csp in caddy: an unconditional Content-Security-Policy besides the api one"
  fi
  # ASVS V13.4.4: TRACE and TRACK are refused.
  has "$f" "$n trace matcher" '@trace method TRACE TRACK'
  has "$f" "$n trace refused" 'respond 405'
  # ASVS V13.4.3 and V13.4.5: no directory listing, no metrics or readiness
  # probe routed to the internet.
  lacks "$f" "$n no file server" '^[[:space:]]*(file_server|browse)'
  lacks "$f" "$n no metrics route" '/metrics|/readyz'
  # ASVS V12.3.3: the upstreams are TLS, checked against the internal CA, and
  # no plain upstream is left.
  has "$f" "$n api upstream over tls" 'reverse_proxy https://api:4000 {'
  has "$f" "$n web upstream over tls" 'reverse_proxy https://web:3000 {'
  has "$f" "$n upstreams trust the internal ca" 'tls_trust_pool file /run/cre/ca/ca.crt'
  lacks "$f" "$n no plain upstream" 'reverse_proxy +(http://)?[a-z]+:[0-9]+'
  lacks "$f" "$n no skipped upstream check" 'tls_insecure_skip_verify'
  # IO-287: Caddy never believes a client X-Forwarded-For (no trusted_proxies,
  # no override), so it replaces the header with the real peer address. The
  # api believes only Caddy's address (TRUSTED_PROXIES, compose_test.sh).
  lacks "$f" "$n trusts no client forwarding header" '^[[:space:]]*(trusted_proxies|trusted_proxies_strict|client_ip_headers)'
  lacks "$f" "$n sets no forwarding header by hand" 'header_(up|down)[[:space:]]+-?X-Forwarded'
done

# ASVS V4.1.2: on plain HTTP only pages redirect to HTTPS; the api refuses.
# shellcheck disable=SC2016 # a literal Caddy placeholder, not a shell variable
has "$prod" "prod http site" 'http://{$SITE_ADDRESS:conriskexpert.com} {'
has "$prod" "prod http api refused" 'respond "HTTPS required" 403'
has "$prod" "prod http pages redirect" 'redir https://{host}{uri} 308'

has "$prod" "prod hsts" 'Strict-Transport-Security "max-age=31536000; includeSubDomains"'
lacks "$prod" "prod hsts no preload" 'Strict-Transport-Security.*preload'
has "$prod" "prod hides server" '-Server'
lacks "$dev" "dev no hsts" 'Strict-Transport-Security'

# Parse with the Caddy image the stacks run (caddy:2-alpine in compose.yaml).
if command -v docker >/dev/null 2>&1; then
  for f in "$prod" "$dev"; do
    n=$(basename "$f")
    if out=$(docker run --rm -e ACME_EMAIL=ops@example.com -v "$f:/etc/caddy/Caddyfile:ro" \
      caddy:2-alpine caddy adapt --config /etc/caddy/Caddyfile 2>&1); then
      ok "$n parses"
    else
      fail "$n parses: $out"
    fi
  done
else
  echo "skip caddy adapt (no docker)"
fi

if [ "$fails" -ne 0 ]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "all passed"
