#!/bin/sh
# Cloudflare mode, live (IO-245). POSIX sh, needs docker, openssl and curl:
#   sh deploy/test/cloudflare_edge_test.sh
# It starts Caddy with the real Caddyfile.cloudflare in front of a stand-in for
# api and web (also Caddy; it answers with the X-Forwarded-For it received) and
# checks what the api would see:
#   - from a peer that is not a Cloudflare address, CF-Connecting-IP and
#     X-Forwarded-For are ignored: the client address is the peer's own
#     (this uses the committed Cloudflare ranges, so the test peer, a Docker
#     address, is outside them);
#   - from a Cloudflare peer (here: the same peer, listed as the only trusted
#     range in a test copy of the list) the api gets exactly the visitor's
#     address in X-Forwarded-For, one entry, IPv4 and IPv6;
#   - Authenticated Origin Pulls: no client certificate, or one from another
#     CA, fails the TLS handshake, also with an SNI that is not the site's;
#   - plain HTTP, TRACE and the security headers are the same as in none mode.
# Cloudflare's own certificates are not used: the test makes its own origin
# certificate and origin-pull CA and mounts them in the same places.
# Without docker it skips, except in CI.
set -u
here=$(cd "$(dirname "$0")" && pwd)
compose="$here/../compose"
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

for tool in docker openssl curl; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    if [ -n "${CI:-}" ]; then
      echo "FAIL $tool is needed in CI"
      exit 1
    fi
    echo "skip $tool not found"
    exit 0
  fi
done
docker info >/dev/null 2>&1 || {
  if [ -n "${CI:-}" ]; then
    echo "FAIL the docker daemon is needed in CI"
    exit 1
  fi
  echo "skip the docker daemon does not answer"
  exit 0
}

work=$(mktemp -d)
chmod 755 "$work"
net=cre-cf-test-$$
cleanup() {
  docker rm -f "$net-up" "$net-a" "$net-b" >/dev/null 2>&1
  docker network rm "$net" >/dev/null 2>&1
  rm -rf "$work"
}
trap cleanup EXIT
img=caddy:2-alpine
site=cf.test

# selfsigned <name> <san>: <name>.pem and <name>.key, no password.
selfsigned() {
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=$1" \
    -addext "subjectAltName=$2" -keyout "$work/$1.key" -out "$work/$1.pem" >/dev/null 2>&1
}
selfsigned origin "DNS:$site"
selfsigned upstream "DNS:api,DNS:web"
selfsigned pull-client "DNS:client"
selfsigned other-client "DNS:client"
mkdir -p "$work/origin" "$work/ca"
cp "$work/origin.pem" "$work/origin/origin.pem"
cp "$work/origin.key" "$work/origin/origin.key"
cp "$work/upstream.pem" "$work/ca/ca.crt"
# The test's origin-pull CA: the one client certificate it accepts.
cp "$work/pull-client.pem" "$work/pull-ca.pem"
chmod 644 "$work"/*.key "$work/origin/origin.key"

docker network create "$net" >/dev/null || {
  echo "FAIL cannot create a docker network"
  exit 1
}

cat >"$work/upstream.Caddyfile" <<'EOF'
{
	auto_https off
}
https://api:4000, https://web:3000 {
	tls /t/upstream.pem /t/upstream.key
	respond "xff={header.X-Forwarded-For}" 200
}
EOF
docker run -d --name "$net-up" --network "$net" --network-alias api --network-alias web \
  -v "$work/upstream.Caddyfile:/etc/caddy/Caddyfile:ro" -v "$work:/t:ro" "$img" >/dev/null

# front <name> <ips file>: Caddy with Caddyfile.cloudflare; sets $port and $port80.
front() {
  docker run -d --name "$net-$1" --network "$net" -p 127.0.0.1::443 -p 127.0.0.1::80 \
    -e SITE_ADDRESS="$site" \
    -v "$compose/Caddyfile.cloudflare:/etc/caddy/Caddyfile:ro" \
    -v "$2:/etc/caddy/cloudflare-ips.caddy:ro" \
    -v "$work/pull-ca.pem:/etc/caddy/cloudflare-origin-pull-ca.pem:ro" \
    -v "$work/origin:/run/cloudflare:ro" \
    -v "$work/ca:/run/cre/ca:ro" "$img" >/dev/null || return 1
  # Both lines look like 127.0.0.1:49153 or 0.0.0.0:49153; the port is the last field.
  port=$(docker port "$net-$1" 443/tcp | head -n 1 | sed 's/.*://')
  port80=$(docker port "$net-$1" 80/tcp | head -n 1 | sed 's/.*://')
}

# get <port> [curl args...]: a request over mTLS with the pull certificate to
# $path (default an api path); prints the body, sets $code (not in a $(...)).
# Extra args go before the URL (-H, -X ...).
get() {
  p=$1
  shift
  code=$(curl -sS -m 10 -o "$work/body" -w '%{http_code}' --resolve "$site:$p:127.0.0.1" \
    --cacert "$work/origin.pem" --cert "$work/pull-client.pem" --key "$work/pull-client.key" \
    "$@" "https://$site:$p${path:-/api/v1/x}" 2>"$work/curl.err") || code=curl-failed
  cat "$work/body" 2>/dev/null
}

# up_wait <port>: the front answers over mTLS (it needs a moment to start).
up_wait() {
  i=0
  while [ $i -lt 40 ]; do
    out=$(get "$1")
    case "$out" in xff=*) return 0 ;; esac
    i=$((i + 1))
    sleep 0.5
  done
  return 1
}

eq() { # eq <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: want '$3', got '$2'"; fi
}

# ---- A: the committed Cloudflare ranges; the test peer is not one of them.
front a "$compose/cloudflare-ips.caddy" || {
  echo "FAIL cannot start Caddy"
  exit 1
}
pa=$port
pa80=$port80
if ! up_wait "$pa"; then
  fail "caddy with Caddyfile.cloudflare does not answer over mTLS: $(docker logs "$net-a" 2>&1 | tail -n 5)"
  echo "$fails failed"
  exit 1
fi
ok "caddy starts with Caddyfile.cloudflare and answers over mTLS"

peer=$(get "$pa" | sed 's/^xff=//')
case "$peer" in
  *[!0-9.:a-f]* | '' | *,*) fail "no CF header: the api sees one peer address: '$peer'" ;;
  *) ok "no CF header: the api sees the TCP peer ($peer)" ;;
esac
case "$peer" in
  "") peer=missing ;;
esac

eq "untrusted peer: CF-Connecting-IP is ignored" \
  "$(get "$pa" -H 'CF-Connecting-IP: 1.2.3.4')" "xff=$peer"
eq "untrusted peer: X-Forwarded-For is ignored" \
  "$(get "$pa" -H 'X-Forwarded-For: 5.6.7.8')" "xff=$peer"
eq "untrusted peer: both together are ignored" \
  "$(get "$pa" -H 'CF-Connecting-IP: 1.2.3.4' -H 'X-Forwarded-For: 5.6.7.8, 9.9.9.9')" "xff=$peer"
eq "untrusted peer: a second X-Forwarded-For line is ignored" \
  "$(get "$pa" -H 'X-Forwarded-For: 5.6.7.8' -H 'X-Forwarded-For: 1.2.3.4')" "xff=$peer"
eq "untrusted peer: web gets the peer too" \
  "$(path=/ get "$pa" -H 'CF-Connecting-IP: 1.2.3.4')" "xff=$peer"

# Authenticated Origin Pulls.
if curl -sS -m 10 -o "$work/body" --resolve "$site:$pa:127.0.0.1" --cacert "$work/origin.pem" \
  "https://$site:$pa/api/v1/x" >/dev/null 2>&1 && grep -q '^xff=' "$work/body"; then
  fail "a client without a certificate is served"
else
  ok "no client certificate: refused"
fi
if curl -sS -m 10 -o "$work/body" --resolve "$site:$pa:127.0.0.1" --cacert "$work/origin.pem" \
  --cert "$work/other-client.pem" --key "$work/other-client.key" \
  "https://$site:$pa/api/v1/x" >/dev/null 2>&1 && grep -q '^xff=' "$work/body"; then
  fail "a client certificate from another CA is served"
else
  ok "a client certificate from another CA: refused"
fi
# Reaching the server by its IP, or with an SNI that is not the site's, must
# not skip the check (Host says the site, SNI says something else).
if curl -ksS -m 10 -o "$work/body" --resolve "other.test:$pa:127.0.0.1" -H "Host: $site" \
  "https://other.test:$pa/api/v1/x" >/dev/null 2>&1 && grep -q '^xff=' "$work/body"; then
  fail "a request with another SNI and the site's Host skips the client certificate"
else
  ok "another SNI with the site's Host: refused"
fi
if curl -ksS -m 10 -o "$work/body" "https://127.0.0.1:$pa/api/v1/x" -H "Host: $site" >/dev/null 2>&1 &&
  grep -q '^xff=' "$work/body"; then
  fail "a request by IP skips the client certificate"
else
  ok "a request by IP address: refused"
fi

# What does not change between modes.
get "$pa" -D "$work/headers" >/dev/null
eq "api request answers 200" "$code" 200
if grep -qi '^strict-transport-security: max-age=31536000; includeSubDomains' "$work/headers" &&
  grep -qi '^x-content-type-options: nosniff' "$work/headers" &&
  grep -qi "^content-security-policy: default-src 'none'; frame-ancestors 'none'" "$work/headers" &&
  grep -qi '^cache-control: no-store' "$work/headers" && ! grep -qi '^server:' "$work/headers"; then
  ok "security headers are on the response"
else
  fail "security headers are missing: $(tr -d '\r' <"$work/headers" | tr '\n' ' ')"
fi
get "$pa" -X TRACE >/dev/null
eq "TRACE is refused" "$code" 405
code=$(curl -sS -m 10 -o /dev/null -w '%{http_code}' --resolve "$site:$pa80:127.0.0.1" "http://$site:$pa80/api/v1/x")
eq "plain http: the api answers 403" "$code" 403
out=$(curl -sS -m 10 -o /dev/null -w '%{http_code} %{redirect_url}' --resolve "$site:$pa80:127.0.0.1" "http://$site:$pa80/page")
eq "plain http: pages redirect to https" "$out" "308 https://$site/page"

# ---- B: the peer is a Cloudflare address (the test list names only it).
case "$peer" in
  *:*) cidr="$peer/128" ;;
  *) cidr="$peer/32" ;;
esac
printf 'trusted_proxies static %s\n' "$cidr" >"$work/ips-b.caddy"
front b "$work/ips-b.caddy" || {
  echo "FAIL cannot start the second Caddy"
  exit 1
}
pb=$port
if ! up_wait "$pb"; then
  fail "the second Caddy does not answer: $(docker logs "$net-b" 2>&1 | tail -n 5)"
else
  eq "cloudflare peer: the api gets the visitor, nothing else" \
    "$(get "$pb" -H 'CF-Connecting-IP: 1.2.3.4')" "xff=1.2.3.4"
  eq "cloudflare peer: a client X-Forwarded-For does not add an entry" \
    "$(get "$pb" -H 'CF-Connecting-IP: 1.2.3.4' -H 'X-Forwarded-For: 5.6.7.8, 9.9.9.9')" "xff=1.2.3.4"
  eq "cloudflare peer: the chain Cloudflare writes is replaced" \
    "$(get "$pb" -H 'CF-Connecting-IP: 1.2.3.4' -H 'X-Forwarded-For: 1.2.3.4, 172.64.0.1')" "xff=1.2.3.4"
  eq "cloudflare peer: an IPv6 visitor" \
    "$(get "$pb" -H 'CF-Connecting-IP: 2001:db8::7')" "xff=2001:db8::7"
  eq "cloudflare peer without CF-Connecting-IP: the peer" "$(get "$pb")" "xff=$peer"
fi

if [ "$fails" -ne 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
