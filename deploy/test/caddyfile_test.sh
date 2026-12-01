#!/bin/sh
# Security headers in the Caddyfiles (IO-264). POSIX sh.
#   sh deploy/test/caddyfile_test.sh
# With docker on PATH it also parses the files with Caddy itself and checks
# the client address settings of the cloudflare Caddyfile in its JSON.
# The live check of that Caddyfile is deploy/test/cloudflare_edge_test.sh.
set -u
here=$(cd "$(dirname "$0")" && pwd)
compose="$here/../compose"
prod="$compose/Caddyfile.prod"
dev="$compose/Caddyfile"
cf="$compose/Caddyfile.cloudflare"
cf_ips="$compose/cloudflare-ips.caddy"
cf_ca="$compose/cloudflare-origin-pull-ca.pem"
fails=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# norm <file>: the lines that do something: no comments, no blanks, no indent.
norm() { sed 's/^[[:space:]]*//; s/[[:space:]]*$//' "$1" | grep -v -e '^#' -e '^$'; }
norm "$prod" >"$work/prod.norm"
norm "$cf" >"$work/cf.norm"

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

for f in "$prod" "$dev" "$cf"; do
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
  # (Caddyfile.cloudflare is the one exception, checked below.)
  [ "$f" = "$cf" ] && continue
  lacks "$f" "$n trusts no client forwarding header" '^[[:space:]]*(trusted_proxies|trusted_proxies_strict|client_ip_headers)'
  lacks "$f" "$n sets no forwarding header by hand" 'header_(up|down)[[:space:]]+-?X-Forwarded'
done

# The cloudflare Caddyfile (IO-245) believes a forwarding header only from
# Cloudflare's published ranges, and then only CF-Connecting-IP.
has "$cf" "cloudflare reads CF-Connecting-IP" 'client_ip_headers CF-Connecting-IP'
has "$cf" "cloudflare imports the ranges file" 'import /etc/caddy/cloudflare-ips.caddy'
has "$cf" "cloudflare api sees the visitor" 'header_up X-Forwarded-For {client_ip}'
has "$cf" "cloudflare origin certificate" 'tls /run/cloudflare/origin.pem /run/cloudflare/origin.key {'
has "$cf" "cloudflare requires the origin-pull certificate" 'mode require_and_verify'
has "$cf" "cloudflare origin-pull ca" 'trust_pool file /etc/caddy/cloudflare-origin-pull-ca.pem'
has "$cf" "cloudflare strict sni" 'strict_sni_host on'
lacks "$cf" "cloudflare has no acme" '^[[:space:]]*(email|acme_ca|issuer|on_demand_tls)|ACME_EMAIL'
lacks "$work/cf.norm" "cloudflare trusts no private or open range" 'private_ranges|0\.0\.0\.0/0|::/0'
lacks "$work/cf.norm" "cloudflare lists no range by hand" '^trusted_proxies'
lacks "$cf" "cloudflare sets no other forwarding header" 'header_(up|down)[[:space:]]+-?X-Forwarded-(Proto|Host)'
# The ranges are one list in one file; the file holds nothing else.
sed 's/[[:space:]\\]//g' "$cf_ips" | grep -v -e '^#' -e '^$' | sed 's/^trusted_proxiesstatic//' | grep -v '^$' >"$work/ranges"
if [ "$(grep -c '^trusted_proxies static' "$cf_ips")" = 1 ] && [ -s "$work/ranges" ] &&
  ! grep -qvE '^([0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}|[0-9a-fA-F:]+/[0-9]{1,3})$' "$work/ranges"; then
  ok "cloudflare ranges file has only CIDR ranges"
else
  fail "cloudflare ranges file has something besides CIDR ranges"
fi
if grep -qE '^(10\.|192\.168\.|127\.|172\.(1[6-9]|2[0-9]|3[01])\.|[fF][dDcC]|[fF][eE]80|::1)' "$work/ranges"; then
  fail "cloudflare ranges file has a private range"
else
  ok "cloudflare ranges file has no private range"
fi
# The cloudflare Caddyfile is the production one with only the global block,
# the tls block and the forwarding header changed: every other line (security
# headers, TRACE, http rules, upstreams) is the same in both modes. Closing
# braces repeat in both files, so they never show up as a difference.
only_cf=$(grep -vxFf "$work/prod.norm" "$work/cf.norm")
only_prod=$(grep -vxFf "$work/cf.norm" "$work/prod.norm")
# shellcheck disable=SC2016 # a literal Caddy placeholder, not a shell variable
want_only_prod='email {$ACME_EMAIL}'
want_only_cf=$(printf '%s\n' 'servers {' 'import /etc/caddy/cloudflare-ips.caddy' \
  'client_ip_headers CF-Connecting-IP' 'strict_sni_host on' 'header_up X-Forwarded-For {client_ip}' \
  'tls /run/cloudflare/origin.pem /run/cloudflare/origin.key {' 'client_auth {' 'mode require_and_verify' \
  'trust_pool file /etc/caddy/cloudflare-origin-pull-ca.pem')
if [ "$only_prod" = "$want_only_prod" ] && [ "$only_cf" = "$want_only_cf" ]; then
  ok "cloudflare Caddyfile differs from the production one only in the edge settings"
else
  fail "cloudflare Caddyfile differs from the production one beyond the edge settings: only in prod: [$only_prod] only in cloudflare: [$only_cf]"
fi

# ASVS V4.1.2: on plain HTTP only pages redirect to HTTPS; the api refuses.
# shellcheck disable=SC2016 # a literal Caddy placeholder, not a shell variable
for f in "$prod" "$cf"; do
  n=$(basename "$f")
  has "$f" "$n http site" 'http://{$SITE_ADDRESS:conriskexpert.com} {'
  has "$f" "$n http api refused" 'respond "HTTPS required" 403'
  has "$f" "$n http pages redirect" 'redir https://{host}{uri} 308'
  has "$f" "$n hsts" 'Strict-Transport-Security "max-age=31536000; includeSubDomains"'
  lacks "$f" "$n hsts no preload" 'Strict-Transport-Security.*preload'
  has "$f" "$n hides server" '-Server'
done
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
  # The cloudflare Caddyfile imports the ranges file, so that is mounted too
  # (the certificates are only read when Caddy runs, not when it adapts).
  if docker run --rm -e SITE_ADDRESS=example.test -v "$cf:/etc/caddy/Caddyfile:ro" \
    -v "$cf_ips:/etc/caddy/cloudflare-ips.caddy:ro" \
    caddy:2-alpine caddy adapt --config /etc/caddy/Caddyfile >"$work/cf.json" 2>"$work/cf.err"; then
    ok "Caddyfile.cloudflare parses"
    if command -v jq >/dev/null 2>&1; then
      # Every server (https and http) trusts exactly the ranges in the file
      # and reads exactly CF-Connecting-IP; there is no other source.
      want=$(LC_ALL=C sort "$work/ranges" | paste -sd, -)
      got=$(jq -r '[.apps.http.servers[] | .trusted_proxies.ranges | sort | join(",")] | unique | join(";")' "$work/cf.json")
      if [ "$got" = "$want" ]; then ok "every server trusts exactly the Cloudflare ranges"; else fail "trusted_proxies: want $want, got $got"; fi
      eq=$(jq -r '[.apps.http.servers[] | .trusted_proxies.source] | unique | join(",")' "$work/cf.json")
      if [ "$eq" = static ]; then ok "trusted_proxies is a static list"; else fail "trusted_proxies source is $eq"; fi
      eq=$(jq -r '[.apps.http.servers[] | .client_ip_headers | join(",")] | unique | join(";")' "$work/cf.json")
      if [ "$eq" = CF-Connecting-IP ]; then ok "client_ip_headers is only CF-Connecting-IP"; else fail "client_ip_headers is $eq"; fi
      eq=$(jq -r '[.. | objects | select(.handler == "reverse_proxy") | .headers.request.set["X-Forwarded-For"] | join(",")] | unique | join(";")' "$work/cf.json")
      if [ "$eq" = '{http.vars.client_ip}' ]; then ok "every upstream gets the client address as X-Forwarded-For"; else fail "X-Forwarded-For upstream header is $eq"; fi
      eq=$(jq -r '[.. | objects | select(.handler == "reverse_proxy")] | length' "$work/cf.json")
      if [ "$eq" = 3 ]; then ok "three upstream routes (healthz, api, web)"; else fail "$eq reverse_proxy routes, want 3"; fi
      eq=$(jq -r '.apps.http.servers | to_entries[] | select(.value.tls_connection_policies != null) | .value.tls_connection_policies[0].client_authentication.mode' "$work/cf.json")
      if [ "$eq" = require_and_verify ]; then ok "the https server requires and verifies a client certificate"; else fail "client_authentication.mode is '$eq'"; fi
      eq=$(jq -r '.apps.tls.automation // "none"' "$work/cf.json")
      if [ "$eq" = none ]; then ok "no ACME automation"; else fail "tls automation is set: $eq"; fi
    else
      echo "skip the JSON checks of Caddyfile.cloudflare (no jq)"
    fi
  else
    fail "Caddyfile.cloudflare parses: $(cat "$work/cf.err")"
  fi
  # caddy validate loads everything the config names: the ranges, the committed
  # origin-pull CA and an origin certificate and key (a throwaway pair here).
  if command -v openssl >/dev/null 2>&1; then
    mkdir "$work/origin"
    openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=example.test \
      -keyout "$work/origin/origin.key" -out "$work/origin/origin.pem" >/dev/null 2>&1
    chmod 644 "$work/origin/origin.key"
    mkdir "$work/ca"
    cp "$work/origin/origin.pem" "$work/ca/ca.crt"
    if out=$(docker run --rm -e SITE_ADDRESS=example.test -v "$cf:/etc/caddy/Caddyfile:ro" \
      -v "$cf_ips:/etc/caddy/cloudflare-ips.caddy:ro" -v "$cf_ca:/etc/caddy/cloudflare-origin-pull-ca.pem:ro" \
      -v "$work/origin:/run/cloudflare:ro" -v "$work/ca:/run/cre/ca:ro" \
      caddy:2-alpine caddy validate --config /etc/caddy/Caddyfile 2>&1); then
      ok "Caddyfile.cloudflare validates with the committed origin-pull CA"
    else
      fail "Caddyfile.cloudflare validates: $out"
    fi
  fi
else
  echo "skip caddy adapt (no docker)"
fi

# The origin-pull CA is Cloudflare's published one, unchanged.
if command -v openssl >/dev/null 2>&1; then
  fp=$(openssl x509 -in "$cf_ca" -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//')
  want_fp=9A:1A:C2:B4:BE:15:F9:F2:7E:EE:20:A7:34:CB:A4:E9:89:8F:61:00:1B:3B:D7:C8:4B:69:B5:6A:3E:25:A2:B9
  if [ "$fp" = "$want_fp" ]; then ok "origin-pull CA fingerprint"; else fail "origin-pull CA fingerprint is '$fp'"; fi
  if openssl x509 -in "$cf_ca" -noout -checkend 0 >/dev/null 2>&1; then
    ok "origin-pull CA has not expired"
  else
    fail "origin-pull CA has expired: replace it (see the header of cloudflare-origin-pull-ca.pem)"
  fi
  if [ "$(grep -c 'BEGIN CERTIFICATE' "$cf_ca")" = 1 ]; then ok "origin-pull CA is one certificate"; else fail "origin-pull CA is not one certificate"; fi
fi

if [ "$fails" -ne 0 ]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "all passed"
